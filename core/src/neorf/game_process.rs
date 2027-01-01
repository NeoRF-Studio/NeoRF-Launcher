use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

use tokio::io::{AsyncBufReadExt, AsyncRead, BufReader};
use tokio::process::{Child, ChildStderr, ChildStdout};

use crate::neorf::game_session::{
    NEORF_NORMAL_CLOSE_GRACE, NeoRFGameManager, NeoRFStartRegistration,
};

fn neorf_exit_code(status: std::io::Result<std::process::ExitStatus>) -> Option<i32> {
    status.ok().and_then(|status| status.code())
}

pub(crate) fn neorf_spawn_supervisor(
    manager: Arc<NeoRFGameManager>,
    session: u64,
    pid: u32,
    mut child: Child,
    registration: NeoRFStartRegistration,
    stdout: Option<ChildStdout>,
    stderr: Option<ChildStderr>,
) {
    crate::neorf::runtime::neorf_runtime().spawn(async move {
        let job = NeoRFChildJob::attach(&child);
        let ready_from_logs = Arc::new(AtomicBool::new(false));
        let stdout_task = stdout.map(|stream| {
            tokio::spawn(neorf_read_log_stream(
                stream,
                manager.clone(),
                session,
                ready_from_logs.clone(),
            ))
        });
        let stderr_task = stderr.map(|stream| {
            tokio::spawn(neorf_read_log_stream(
                stream,
                manager.clone(),
                session,
                ready_from_logs.clone(),
            ))
        });
        let stop = registration.stop;
        let mut stopping = false;
        let mut forced = false;
        let mut deadline: Option<tokio::time::Instant> = None;
        let mut ticker = tokio::time::interval(Duration::from_millis(100));
        ticker.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
        let mut announced_ready = false;

        loop {
            tokio::select! {
                biased;
                status = child.wait() => {
                    let code = neorf_exit_code(status);
                    let mut stdout_task = stdout_task;
                    let mut stderr_task = stderr_task;
                    let drain = async {
                        if let Some(task) = stdout_task.take() {
                            let _ = task.await;
                        }
                        if let Some(task) = stderr_task.take() {
                            let _ = task.await;
                        }
                    };
                    if tokio::time::timeout(Duration::from_millis(700), drain).await.is_err() {
                        if let Some(task) = stdout_task.take() {
                            task.abort();
                        }
                        if let Some(task) = stderr_task.take() {
                            task.abort();
                        }
                    }
                    manager.mark_exited(session, code);
                    return;
                }
                _ = stop.notified(), if !stopping => {
                    stopping = true;
                    let windows = neorf_close_windows_for_process(pid);
                    if windows == 0 {
                        forced = true;
                        manager.mark_forced(session);
                        neorf_terminate_child(job.as_ref(), &mut child);
                        deadline = None;
                    } else {
                        deadline = Some(tokio::time::Instant::now() + NEORF_NORMAL_CLOSE_GRACE);
                    }
                }
                _ = async {
                    let until = deadline.expect("deadline checked before waiting");
                    tokio::time::sleep_until(until).await;
                }, if deadline.is_some() && !forced => {
                    forced = true;
                    manager.mark_forced(session);
                    neorf_terminate_child(job.as_ref(), &mut child);
                    deadline = None;
                }
                _ = ticker.tick(), if !announced_ready => {
                    if ready_from_logs.load(Ordering::Relaxed)
                        || neorf_owns_visible_window(pid)
                    {
                        announced_ready = true;
                        manager.mark_ready(session);
                    }
                }
            }
        }
    });
}

async fn neorf_read_log_stream<R: AsyncRead + Unpin>(
    stream: R,
    manager: Arc<NeoRFGameManager>,
    session: u64,
    ready_from_logs: Arc<AtomicBool>,
) {
    let mut reader = BufReader::new(stream);
    let mut buffer = Vec::new();
    loop {
        buffer.clear();
        match reader.read_until(b'\n', &mut buffer).await {
            Ok(0) | Err(_) => break,
            Ok(_) => {
                let line = String::from_utf8_lossy(&buffer);
                let line = line.trim_end_matches(['\r', '\n']);
                if neorf_is_ready_line(line) {
                    ready_from_logs.store(true, Ordering::Relaxed);
                }
                manager.note_crash_signal(session, line);
                manager.append_log(session, line);
            }
        }
    }
}

fn neorf_is_ready_line(line: &str) -> bool {
    let lower = line.to_ascii_lowercase();
    lower.contains("sound engine started")
        || lower.contains("narrator library for x64 successfully loaded")
        || (lower.contains("created:") && lower.contains("atlas"))
}

#[cfg(windows)]
struct NeoRFChildJob {
    handle: usize,
}

#[cfg(windows)]
unsafe impl Send for NeoRFChildJob {}

#[cfg(windows)]
impl NeoRFChildJob {
    fn attach(child: &Child) -> Option<Self> {
        use windows_sys::Win32::Foundation::CloseHandle;
        use windows_sys::Win32::System::JobObjects::{AssignProcessToJobObject, CreateJobObjectW};

        let handle = unsafe { CreateJobObjectW(std::ptr::null(), std::ptr::null()) };
        if handle.is_null() {
            return None;
        }
        let process = child.raw_handle()?;
        let assigned = unsafe { AssignProcessToJobObject(handle, process) };
        if assigned == 0 {
            unsafe { CloseHandle(handle) };
            return None;
        }
        Some(Self {
            handle: handle as usize,
        })
    }

    fn terminate(&self) {
        use windows_sys::Win32::System::JobObjects::TerminateJobObject;
        unsafe {
            TerminateJobObject(self.handle as windows_sys::Win32::Foundation::HANDLE, 1);
        }
    }
}

#[cfg(windows)]
impl Drop for NeoRFChildJob {
    fn drop(&mut self) {
        use windows_sys::Win32::Foundation::CloseHandle;
        unsafe {
            CloseHandle(self.handle as windows_sys::Win32::Foundation::HANDLE);
        }
    }
}

#[cfg(not(windows))]
struct NeoRFChildJob;

#[cfg(not(windows))]
impl NeoRFChildJob {
    fn attach(_child: &Child) -> Option<Self> {
        Some(Self)
    }
}

fn neorf_terminate_child(job: Option<&NeoRFChildJob>, child: &mut Child) {
    #[cfg(windows)]
    if let Some(job) = job {
        job.terminate();
        return;
    }
    #[cfg(not(windows))]
    let _ = job;
    let _ = child.start_kill();
}

#[cfg(windows)]
fn neorf_close_windows_for_process(pid: u32) -> usize {
    use windows_sys::Win32::Foundation::{HWND, LPARAM};
    use windows_sys::Win32::UI::WindowsAndMessaging::{
        EnumWindows, IsWindowVisible, PostMessageW, WM_CLOSE,
    };

    #[repr(C)]
    struct NeoRFCloseState {
        pid: u32,
        posted: usize,
    }

    unsafe extern "system" fn callback(window: HWND, lparam: LPARAM) -> windows_sys::core::BOOL {
        let state = unsafe { &mut *(lparam as *mut NeoRFCloseState) };
        let mut owner = 0u32;
        unsafe {
            windows_sys::Win32::UI::WindowsAndMessaging::GetWindowThreadProcessId(
                window,
                &mut owner as *mut u32,
            );
        }
        if owner == state.pid && unsafe { IsWindowVisible(window) } != 0 {
            if unsafe { PostMessageW(window, WM_CLOSE, 0, 0) } != 0 {
                state.posted += 1;
            }
        }
        1
    }

    let mut state = NeoRFCloseState { pid, posted: 0 };
    unsafe {
        EnumWindows(Some(callback), &mut state as *mut NeoRFCloseState as isize);
    }
    state.posted
}

#[cfg(not(windows))]
fn neorf_close_windows_for_process(_pid: u32) -> usize {
    0
}

#[cfg(windows)]
fn neorf_owns_visible_window(pid: u32) -> bool {
    use windows_sys::Win32::Foundation::{HWND, LPARAM};
    use windows_sys::Win32::UI::WindowsAndMessaging::{
        EnumWindows, GetWindowThreadProcessId, IsWindowVisible,
    };

    #[repr(C)]
    struct NeoRFWindowState {
        pid: u32,
        found: bool,
    }

    unsafe extern "system" fn callback(window: HWND, lparam: LPARAM) -> windows_sys::core::BOOL {
        let state = unsafe { &mut *(lparam as *mut NeoRFWindowState) };
        let mut owner = 0u32;
        unsafe {
            GetWindowThreadProcessId(window, &mut owner as *mut u32);
        }
        if owner == state.pid && unsafe { IsWindowVisible(window) } != 0 {
            state.found = true;
            return 0;
        }
        1
    }

    let mut state = NeoRFWindowState { pid, found: false };
    unsafe {
        EnumWindows(Some(callback), &mut state as *mut NeoRFWindowState as isize);
    }
    state.found
}

#[cfg(not(windows))]
fn neorf_owns_visible_window(_pid: u32) -> bool {
    false
}

#[cfg(test)]
mod tests {
    use std::time::Duration;

    use super::*;
    use crate::neorf::game_session::{NeoRFGameManager, NeoRFGameState};
    use tokio::process::Command;

    async fn start_fixture(
        manager: &Arc<NeoRFGameManager>,
        key: &str,
        args: &[&str],
    ) -> (
        u64,
        u32,
        Child,
        Option<ChildStdout>,
        Option<ChildStderr>,
        NeoRFStartRegistration,
    ) {
        let mut command = if cfg!(windows) {
            Command::new("cmd.exe")
        } else {
            Command::new("/bin/sh")
        };
        let shell_flag = if cfg!(windows) { "/C" } else { "-c" };
        command
            .args([shell_flag, &args.join(" ")])
            .stdin(std::process::Stdio::null())
            .stdout(std::process::Stdio::piped())
            .stderr(std::process::Stdio::piped());
        let mut child = command.spawn().unwrap();
        let pid = child.id().unwrap();
        let session = manager.begin_start(key, key).unwrap();
        let registration = manager.mark_running(session, pid).unwrap();
        let stdout = child.stdout.take();
        let stderr = child.stderr.take();
        (session, pid, child, stdout, stderr, registration)
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn logs_are_captured_redacted_and_ready_comes_from_output() {
        let manager = NeoRFGameManager::new();
        let (session, pid, child, stdout, stderr, registration) = start_fixture(
            &manager,
            "logs-ready",
            &[if cfg!(windows) {
                "echo token secret-token& echo Sound engine started& ping -n 21 127.0.0.1 >nul"
            } else {
                "echo token secret-token; echo Sound engine started; sleep 20"
            }],
        )
        .await;
        manager.set_secrets(vec!["secret-token".to_owned()]);
        neorf_spawn_supervisor(
            manager.clone(),
            session,
            pid,
            child,
            registration,
            stdout,
            stderr,
        );
        let mut ready = false;
        for _ in 0..80 {
            if manager.snapshot().state == NeoRFGameState::Running {
                ready = true;
                break;
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        assert!(ready);
        let page = manager.log_page(0, 100);
        let all = page.lines.join("\n");
        assert!(all.contains("token ***"), "{all}");
        assert!(all.contains("Sound engine started"));
        assert!(!all.contains("secret-token"));
        let _ = manager.begin_stop_current().unwrap();
        let status = manager
            .wait_until_exited(session, Duration::from_secs(10))
            .await;
        assert_eq!(status.state, NeoRFGameState::Idle);
        assert_eq!(status.exit_reason.as_deref(), Some("force_stopped"));
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn natural_exit_is_observed_without_a_stop_request() {
        let manager = NeoRFGameManager::new();
        let (session, pid, child, stdout, stderr, registration) = start_fixture(
            &manager,
            "natural-exit",
            &[if cfg!(windows) {
                "echo Sound engine started& ping -n 2 127.0.0.1 >nul& exit /b 7"
            } else {
                "echo Sound engine started; sleep 0.2; exit 7"
            }],
        )
        .await;
        neorf_spawn_supervisor(
            manager.clone(),
            session,
            pid,
            child,
            registration,
            stdout,
            stderr,
        );
        let status = manager
            .wait_until_exited(session, Duration::from_secs(10))
            .await;
        assert_eq!(status.state, NeoRFGameState::Idle);
        assert_eq!(status.exit_code, Some(7));
        assert_eq!(status.exit_reason.as_deref(), Some("crashed"));
        assert!(manager.begin_start("x", "natural-exit-next").is_ok());
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn stop_without_a_window_terminates_the_owned_child_and_permits_relaunch() {
        let manager = NeoRFGameManager::new();
        let (session, pid, child, stdout, stderr, registration) =
            start_fixture(
                &manager,
                "force-stop",
                &[if cfg!(windows) {
                    "ping -n 31 127.0.0.1 >nul"
                } else {
                    "sleep 30"
                }],
            )
            .await;
        neorf_spawn_supervisor(
            manager.clone(),
            session,
            pid,
            child,
            registration,
            stdout,
            stderr,
        );
        let _ = manager.begin_stop_current().unwrap();
        let status = manager
            .wait_until_exited(session, Duration::from_secs(8))
            .await;
        assert_eq!(status.state, NeoRFGameState::Idle);
        assert_eq!(status.exit_reason.as_deref(), Some("force_stopped"));
        assert!(manager.begin_start("x", "force-stop-next").is_ok());
    }

    #[cfg(windows)]
    fn write_winforms_script(dir: &std::path::Path) -> std::path::PathBuf {
        let script = dir.join("window.ps1");
        let ready = dir.join("ready.txt");
        let closed = dir.join("closed.txt");
        let text = format!(
            "Add-Type -AssemblyName System.Windows.Forms\n\
             $form = New-Object System.Windows.Forms.Form\n\
             $form.Text = 'NEORF STOP TEST'\n\
             $form.Width = 280; $form.Height = 140\n\
             $form.add_Shown({{ [System.IO.File]::WriteAllText('{}','ready'); $form.Activate() }})\n\
             $form.add_FormClosing({{ [System.IO.File]::WriteAllText('{}','closed') }})\n\
             [System.Windows.Forms.Application]::Run($form)\n",
            ready.display(),
            closed.display()
        );
        std::fs::write(&script, text).unwrap();
        script
    }

    #[cfg(windows)]
    async fn wait_for_file(path: &std::path::Path, timeout: Duration) -> bool {
        let until = std::time::Instant::now() + timeout;
        while std::time::Instant::now() < until {
            if path.exists() {
                return true;
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        false
    }

    #[cfg(windows)]
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn stop_posts_wm_close_to_owned_window_and_game_handles_shutdown() {
        let dir = std::env::temp_dir().join(format!("neorf-stop-window-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let script = write_winforms_script(&dir);
        let manager = NeoRFGameManager::new();
        let session = manager
            .begin_start("window-test", "window-stop-real")
            .unwrap();
        let mut child = Command::new("powershell.exe")
            .args(["-NoProfile", "-STA", "-ExecutionPolicy", "Bypass", "-File"])
            .arg(&script)
            .stdin(std::process::Stdio::null())
            .stdout(std::process::Stdio::piped())
            .stderr(std::process::Stdio::piped())
            .spawn()
            .unwrap();
        let pid = child.id().unwrap();
        let ready = dir.join("ready.txt");
        let registration = manager.mark_running(session, pid).unwrap();
        let stdout = child.stdout.take();
        let stderr = child.stderr.take();
        neorf_spawn_supervisor(
            manager.clone(),
            session,
            pid,
            child,
            registration,
            stdout,
            stderr,
        );
        assert!(wait_for_file(&ready, Duration::from_secs(20)).await);
        let mut was_ready = false;
        for _ in 0..40 {
            if manager.snapshot().state == NeoRFGameState::Running {
                was_ready = true;
                break;
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        assert!(was_ready, "visible owned window must mark the game ready");
        let _ = manager.begin_stop_current().unwrap();
        let status = manager
            .wait_until_exited(session, Duration::from_secs(12))
            .await;
        assert_eq!(status.exit_reason.as_deref(), Some("stopped"));
        assert!(dir.join("closed.txt").exists());
        let _ = std::fs::remove_dir_all(dir);
    }
}
