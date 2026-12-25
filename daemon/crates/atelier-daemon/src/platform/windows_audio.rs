//! Windows のアプリ別音量（Core Audio。音量ミキサーと同じもの）。**実機では未確認**。
//!
//! - 有効な出力デバイスすべての「オーディオセッション」を一覧にする（Linux の sink-input に当たる）。
//!   同じアプリの複数のセッションは [`crate::audio::group`] が1つにまとめる
//! - 変更は `ISimpleAudioVolume`（アプリごとの音量。デバイス全体の音量は変えない。上限は 100%）
//! - 外部での変化は、接続がある間だけ1秒ごとに一覧を読み直して比べる（[`super::presence_poll`]）。
//!   通知の受け取り（COM のコールバック）は登録する対象がデバイス・セッションごとに必要で複雑なので、使っていない
//!
//! COM のオブジェクトは別スレッドへ渡せないので持ち続けず、呼ばれるたびに取り直す。

use std::collections::HashMap;
use std::sync::mpsc::{self, Sender};
use std::thread;
use std::time::Duration;

use ::windows::Win32::Foundation::{CloseHandle, S_OK};
use ::windows::Win32::Media::Audio::{
    AudioSessionStateActive, AudioSessionStateExpired, DEVICE_STATE_ACTIVE, IAudioSessionControl2,
    IAudioSessionManager2, IMMDeviceEnumerator, ISimpleAudioVolume, MMDeviceEnumerator, eConsole, eRender,
};
use ::windows::Win32::System::Com::{CLSCTX_ALL, COINIT_MULTITHREADED, CoCreateInstance, CoTaskMemFree};
use ::windows::Win32::System::Threading::{
    OpenProcess, PROCESS_NAME_WIN32, PROCESS_QUERY_LIMITED_INFORMATION, QueryFullProcessImageNameW,
};
use ::windows::core::{Interface, PWSTR};
use atelier_ipc::message::{ErrorBody, ErrorCode};
use atelier_ipc::server::Broadcaster;

use super::audio::{AudioBackend, AudioStream, OnChange, WatchGuard};
use super::presence_poll::{self, Signal};
use super::win_logic::{
    SYSTEM_SOUNDS_ID, SYSTEM_SOUNDS_NAME, names_from_image, percent_to_scalar, scalar_to_percent,
    usable_display_name,
};
use super::windows_com::ComGuard;

/// 外部での変化を確かめる間隔。
const POLL: Duration = Duration::from_secs(1);

#[derive(Default)]
pub struct WindowsAudio {
    /// セッションの識別子（文字列）→ こちらで振る番号。一覧と変更の間で同じセッションを指すため。
    numbers: HashMap<String, u32>,
    next: u32,
    /// 接続の有無を知るため。`default()` は誰も繋がっていない空のもの（監視の中の読み取り用）。
    broadcaster: Broadcaster,
}

fn failed(e: &::windows::core::Error) -> ErrorBody {
    ErrorBody::new(
        ErrorCode::ExecutionFailed,
        format!("Core Audio の操作に失敗しました: {}", e.message()),
    )
}

/// Core Audio が確保した文字列を読み取って解放する。
///
/// # Safety
/// `s` は null か、`CoTaskMemAlloc` で確保された NUL 終端の文字列で、呼び出し後は使わないこと。
unsafe fn take_string(s: PWSTR) -> Option<String> {
    if s.is_null() {
        return None;
    }
    // SAFETY: 関数の約束どおり、NUL 終端の有効な文字列
    let text = unsafe { s.to_string() }.ok();
    // SAFETY: 同じく、解放するのは1回だけ
    unsafe { CoTaskMemFree(Some(s.0.cast_const().cast())) };
    text
}

/// プロセスの実行ファイルのパス。権限の高いプロセスなどは読めないことがある。
fn image_path(pid: u32) -> Option<String> {
    let mut buf = [0u16; 1024];
    let mut len = buf.len() as u32;
    // SAFETY: 読み取り専用の最小の権限で開き、`len` に入る大きさの `buf` に書かせて、すぐ閉じる
    unsafe {
        let process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid).ok()?;
        let result =
            QueryFullProcessImageNameW(process, PROCESS_NAME_WIN32, PWSTR(buf.as_mut_ptr()), &mut len);
        let _ = CloseHandle(process);
        result.ok()?;
    }
    String::from_utf16(buf.get(..len as usize)?).ok()
}

impl WindowsAudio {
    pub fn new(broadcaster: Broadcaster) -> Self {
        Self {
            broadcaster,
            ..Self::default()
        }
    }

    /// 再生中のセッションを順に `visit` に渡す。
    fn each_session(
        &mut self,
        mut visit: impl FnMut(AudioStream, &ISimpleAudioVolume),
    ) -> Result<(), ErrorBody> {
        // 変数は宣言と逆順に捨てられるので、最初に宣言した COM の解除が最後になる
        let _com = ComGuard::new(COINIT_MULTITHREADED);
        // SAFETY: 標準の COM クラスを作る。戻り値の型がインターフェースを決める
        let enumerator: IMMDeviceEnumerator =
            unsafe { CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL) }.map_err(|e| failed(&e))?;
        // SAFETY: 有効なインターフェースに定数を渡すだけ
        let devices =
            unsafe { enumerator.EnumAudioEndpoints(eRender, DEVICE_STATE_ACTIVE) }.map_err(|e| failed(&e))?;
        // SAFETY: 同上
        let count = unsafe { devices.GetCount() }.map_err(|e| failed(&e))?;
        let mut seen = Vec::new();
        for d in 0..count {
            // 一覧の途中で抜かれたデバイスや、終わったセッションは飛ばす
            // SAFETY: `d` は範囲内
            let sessions = unsafe {
                devices
                    .Item(d)
                    .and_then(|dev| dev.Activate::<IAudioSessionManager2>(CLSCTX_ALL, None))
                    .and_then(|m| m.GetSessionEnumerator())
            };
            let Ok(sessions) = sessions else { continue };
            // SAFETY: 有効なインターフェース
            for i in 0..unsafe { sessions.GetCount() }.unwrap_or(0) {
                // SAFETY: `i` は範囲内
                let session =
                    unsafe { sessions.GetSession(i) }.and_then(|s| s.cast::<IAudioSessionControl2>());
                let Ok(session) = session else { continue };
                if let Some((key, stream, volume)) = self.read_session(&session) {
                    seen.push(key);
                    visit(stream, &volume);
                }
            }
        }
        // 消えたセッションの番号は忘れる
        self.numbers.retain(|key, _| seen.contains(key));
        Ok(())
    }

    fn read_session(
        &mut self,
        session: &IAudioSessionControl2,
    ) -> Option<(String, AudioStream, ISimpleAudioVolume)> {
        // SAFETY: すべて有効なインターフェースの読み取り。返る文字列は take_string が解放する
        unsafe {
            let state = session.GetState().ok()?;
            if state == AudioSessionStateExpired {
                return None;
            }
            let system = session.IsSystemSoundsSession() == S_OK;
            // システム音のセッションは常にあるので、鳴っている間だけ出す（Linux と同じ見え方）
            if system && state != AudioSessionStateActive {
                return None;
            }
            let (binary, app_name) = if system {
                (
                    Some(SYSTEM_SOUNDS_ID.to_owned()),
                    Some(SYSTEM_SOUNDS_NAME.to_owned()),
                )
            } else {
                let image = session
                    .GetProcessId()
                    .ok()
                    .and_then(image_path)
                    .and_then(|p| names_from_image(&p));
                let (binary, stem) = image.unzip();
                let display = session
                    .GetDisplayName()
                    .ok()
                    .and_then(|s| take_string(s))
                    .and_then(|s| usable_display_name(&s));
                (binary, display.or(stem))
            };
            let key = take_string(session.GetSessionInstanceIdentifier().ok()?)?;
            let volume: ISimpleAudioVolume = session.cast().ok()?;
            let percent = scalar_to_percent(volume.GetMasterVolume().ok()?);
            let muted = volume.GetMute().ok()?.as_bool();
            let index = *self.numbers.entry(key.clone()).or_insert_with(|| {
                self.next = self.next.wrapping_add(1);
                self.next
            });
            let stream = AudioStream {
                index,
                binary,
                app_name,
                media_name: None,
                volumes: vec![percent],
                muted,
            };
            Some((key, stream, volume))
        }
    }

    /// 番号 `index` のセッションに `change` をする。
    fn change(
        &mut self,
        index: u32,
        change: impl Fn(&ISimpleAudioVolume) -> ::windows::core::Result<()>,
    ) -> Result<(), ErrorBody> {
        let mut result = None;
        self.each_session(|stream, volume| {
            if stream.index == index {
                result = Some(change(volume));
            }
        })?;
        match result {
            Some(r) => r.map_err(|e| failed(&e)),
            None => Err(ErrorBody::new(
                ErrorCode::ExecutionFailed,
                "再生が終わったので変更できません",
            )),
        }
    }
}

impl AudioBackend for WindowsAudio {
    fn streams(&mut self) -> Result<Vec<AudioStream>, ErrorBody> {
        let mut streams = Vec::new();
        self.each_session(|stream, _| streams.push(stream))?;
        Ok(streams)
    }

    fn set_volume(&mut self, index: u32, percent: u32) -> Result<(), ErrorBody> {
        self.change(index, |v| {
            // SAFETY: 有効なインターフェース。イベントの識別子は使わないので null
            unsafe { v.SetMasterVolume(percent_to_scalar(percent), std::ptr::null()) }
        })
    }

    fn set_mute(&mut self, index: u32, muted: bool) -> Result<(), ErrorBody> {
        self.change(index, |v| {
            // SAFETY: 同上
            unsafe { v.SetMute(muted, std::ptr::null()) }
        })
    }

    fn watch(&mut self, on_change: OnChange) -> Option<WatchGuard> {
        let (signals, received) = mpsc::channel();
        let presence = signals.clone();
        self.broadcaster.on_presence(move |watched| {
            // 監視が終わった後は届かないだけ
            let _ = presence.send(Signal::Watched(watched));
        });
        // `move` で受け口と通知先の所有権をスレッドに渡す（スレッドはこの関数より長生きする）
        let thread = thread::Builder::new().name("audio-watch".into()).spawn(move || {
            // 番号の表は監視専用に持つ（変化が分かればよい）
            let mut audio = WindowsAudio::default();
            presence_poll::run(&received, POLL, || audio.streams().map_err(|e| e.code), on_change);
        });
        match thread {
            Ok(thread) => Some(Box::new(Watcher {
                signals,
                thread: Some(thread),
            })),
            Err(e) => {
                log::warn!("音量の監視を始められません: {e}");
                None
            }
        }
    }
}

/// 監視スレッドの持ち手。drop するとスレッドを止めて、終わるのを待つ。
struct Watcher {
    signals: Sender<Signal>,
    thread: Option<thread::JoinHandle<()>>,
}

impl Drop for Watcher {
    fn drop(&mut self) {
        // 接続の有無を知らせる側も送り口を持っているので、明示的に止める合図を送る
        let _ = self.signals.send(Signal::Stop);
        if let Some(t) = self.thread.take() {
            let _ = t.join();
        }
    }
}

/// 診断: 既定の出力デバイスを開けるか。
pub fn check_default_output() -> Result<(), String> {
    let _com = ComGuard::new(COINIT_MULTITHREADED);
    // SAFETY: 標準の COM クラスを作り、既定の再生デバイスのセッション管理を取るだけ（何も変えない）
    let result: ::windows::core::Result<()> = unsafe {
        CoCreateInstance::<_, IMMDeviceEnumerator>(&MMDeviceEnumerator, None, CLSCTX_ALL)
            .and_then(|e| e.GetDefaultAudioEndpoint(eRender, eConsole))
            .and_then(|d| d.Activate::<IAudioSessionManager2>(CLSCTX_ALL, None))
            .map(drop)
    };
    result.map_err(|e| format!("既定の出力デバイスを開けません: {}", e.message()))
}
