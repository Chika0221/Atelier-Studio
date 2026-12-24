//! アプリ別音量の DTO（ipc.md §4.32〜§4.34・§5.11）。

use serde::{Deserialize, Serialize};

use crate::message::ErrorBody;

/// 再生中のアプリ1つ。同じアプリの複数の再生はまとめてある。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AudioApp {
    /// OS に依存しない論理名。
    pub id: String,
    /// 表示名。
    pub name: String,
    /// 音量の %（100 を超えることがある）。
    pub volume: u32,
    pub muted: bool,
    /// まとめた再生の数。
    pub streams: u32,
}

/// `audio.list` の result と `audio.changed` の data。
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize)]
pub struct AudioState {
    pub apps: Vec<AudioApp>,
    /// 一覧を読めなかった理由（`audio.changed` だけ）。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub error: Option<ErrorBody>,
}

/// §4.33 `audio.set_volume` の params。0〜100 の範囲はデーモン本体で確かめる。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AudioSetVolumeParams {
    pub id: String,
    pub volume: u32,
}

/// §4.34 `audio.set_mute` の params。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AudioSetMuteParams {
    pub id: String,
    pub muted: bool,
}
