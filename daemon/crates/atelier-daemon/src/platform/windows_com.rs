//! COM の初期化（Core Audio と `ShellExecuteW` が使う）。
//!
//! COM は**スレッドごと**に初期化し、同じスレッドで対になる解除を呼ぶ。忘れないように、
//! 値が捨てられるとき（`Drop`）に解除する形にする（RAII。Dart の `try` / `finally` を型にしたもの）。

use std::marker::PhantomData;

use ::windows::Win32::System::Com::{COINIT, CoInitializeEx, CoUninitialize};

pub struct ComGuard {
    /// 自分で初期化したか（解除が要るか）。
    owned: bool,
    /// 生ポインタ型を持たせると、この値は別のスレッドへ渡せなくなる（解除は同じスレッドでする決まり）。
    _not_send: PhantomData<*const ()>,
}

impl ComGuard {
    pub fn new(mode: COINIT) -> Self {
        // SAFETY: 引数は予約の None とモードだけ。成功した分は Drop で必ず対にして解除する
        let result = unsafe { CoInitializeEx(None, mode) };
        Self {
            // 失敗（別のモードで初期化済み = RPC_E_CHANGED_MODE）のときは、解除してはいけない
            owned: result.is_ok(),
            _not_send: PhantomData,
        }
    }
}

impl Drop for ComGuard {
    fn drop(&mut self) {
        if self.owned {
            // SAFETY: このスレッドで成功した CoInitializeEx と対になる呼び出し
            unsafe { CoUninitialize() };
        }
    }
}
