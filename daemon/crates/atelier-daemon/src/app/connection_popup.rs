//! キーボードの接続の変化をポップアップで知らせる。
//!
//! 通信エラーでの繋ぎ直しや Vialモードの出入りでは知らせないように、「最後に知らせたキーボード」を
//! 覚えておき、列挙のたびに突き合わせる。

use atelier_core::geometry::place_keys;
use atelier_core::popup::{Action, PopupKey, PopupMessage, Target, diagram_bounds};
use atelier_hid::via;

use super::App;
use crate::keyboard::ConnectedKeyboard;

/// 最後に「接続」を知らせたキーボード。
pub(super) struct Announced {
    uid: u64,
    path: String,
    name: String,
}

impl App {
    /// 知らせたキーボードが、候補の一覧から消えたか。
    pub(super) fn announced_is_gone(&self, paths: &[String]) -> bool {
        self.announced.as_ref().is_some_and(|a| !paths.contains(&a.path))
    }

    /// 「取り外し」を知らせる（知らせたキーボードがあれば1回だけ）。
    pub(super) fn announce_removed(&mut self) {
        if let Some(a) = self.announced.take() {
            self.popup.show(message(Action::Disconnected, a.name, None));
        }
    }

    /// 繋がったキーボードを突き合わせる。`gone` は前のキーボードが候補から消えていたか。
    ///
    /// 同じキーボード（UID）なら、場所が変わっていても知らせずに覚え直す。
    pub(super) fn announce_connected(&mut self, kb: &mut ConnectedKeyboard, gone: bool) {
        let name = kb.to_info().name;
        let same = self.announced.as_ref().is_some_and(|a| a.uid == kb.uid);
        if !same {
            if gone {
                self.announce_removed();
            }
            self.popup
                .show(message(Action::Connected, name.clone(), diagram(kb)));
        }
        self.announced = Some(Announced {
            uid: kb.uid,
            path: kb.info.path.clone(),
            name,
        });
    }
}

/// 今のレイアウトオプションで見えるキーの形。描けない配列なら `None`。
///
/// オプションの値が読めなくても接続は失敗させず、選択肢 0 の配列にする（通信が本当に切れていれば、
/// この後の読み取りで扱う）。
fn diagram(kb: &mut ConnectedKeyboard) -> Option<Vec<PopupKey>> {
    let choices = if kb.definition.labels.is_empty() {
        Vec::new()
    } else {
        match via::get_layout_options(kb.dev.as_mut()) {
            Ok(value) => kb.definition.decode_layout_options(value),
            Err(e) => {
                log::warn!("レイアウトオプションを読めないので、既定の配列図にします: {e}");
                Vec::new()
            }
        }
    };
    let keys: Vec<PopupKey> = place_keys(&kb.definition.keys, &choices)
        .into_iter()
        .map(|k| PopupKey {
            x: k.x,
            y: k.y,
            w: k.w,
            h: k.h,
            r: k.r,
            rx: k.rx,
            ry: k.ry,
        })
        .collect();
    diagram_bounds(&keys).is_some().then_some(keys)
}

fn message(action: Action, name: String, layout: Option<Vec<PopupKey>>) -> PopupMessage {
    PopupMessage::Connection {
        target: Target::Keyboard,
        action,
        name,
        layout,
    }
}
