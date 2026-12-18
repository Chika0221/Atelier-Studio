//! 32 バイト固定の「要求 → 応答」の往復。
//!
//! VIA / Vial ファームは受け取ったバッファを（値を書き換えて）そのまま送り返す
//! （vial-qmk `quantum/via.c` の `raw_hid_receive` 末尾: `raw_hid_send(data, length)`）。
//! なので、1 要求につき 1 応答を読めばよい。
//!
//! 送る前に、読み残しのレポートを捨てる。将来 Atelier Board の非同期通知（`0xC0`〜`0xC3`）が
//! 混ざってきても、前の要求の応答と取り違えないようにするため（振り分けは本来 router の仕事。
//! 今は通知を有効化しないので、ここでは捨てるだけ）。

use crate::{HidError, REPORT_LEN, RawHid, Report};

/// 応答を待つ時間。vial-gui `util.py` の `hid_send` と同じ 500ms。
pub const READ_TIMEOUT_MS: i32 = 500;
/// 応答が無いときに送り直す回数（初回を含む）。
pub const ATTEMPTS: usize = 3;

/// 要求を送って応答を1つ受け取る。`request` が 32 バイトに満たなければ 0 で埋める。
pub fn transact(dev: &mut dyn RawHid, request: &[u8]) -> Result<Report, HidError> {
    if request.len() > REPORT_LEN {
        return Err(HidError::Protocol(format!(
            "要求が {REPORT_LEN} バイトを超えています"
        )));
    }
    let mut report = [0u8; REPORT_LEN];
    report[..request.len()].copy_from_slice(request);

    let mut last_err = HidError::Timeout;
    for _ in 0..ATTEMPTS {
        // 読み残しを捨てる（タイムアウト 0 で空になるまで）
        while dev.read_report(0)?.is_some() {}

        if let Err(e) = dev.write_report(&report) {
            last_err = e;
            continue;
        }
        match dev.read_report(READ_TIMEOUT_MS)? {
            Some(resp) => return Ok(resp),
            None => last_err = HidError::Timeout,
        }
    }
    Err(last_err)
}
