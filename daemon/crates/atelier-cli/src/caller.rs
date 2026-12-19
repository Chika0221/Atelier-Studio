//! 呼び出し元の判定（上位仕様 7.7.5.2）。**標準入力が TTY か**で自動的に決める。
//!
//! エージェント用のフラグ（`--agent` など）を付けさせる方式は、付け忘れたら素通りになるので使わない。

/// 判定の材料。テストで差し替えられるように、環境から読む部分を分けてある。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CallerInfo {
    /// 標準入力が TTY か。
    pub interactive: bool,
    /// 環境変数 `ATELIER_AGENT_SESSION=1` があるか（TTY があっても非対話扱いにする）。
    pub agent_session: bool,
}

impl CallerInfo {
    /// 環境変数の値から。空・`0`・`false` は「無い」扱い。
    pub fn new(stdin_is_tty: bool, agent_session_env: Option<&str>) -> Self {
        let agent_session = agent_session_env
            .map(str::trim)
            .is_some_and(|v| !v.is_empty() && v != "0" && !v.eq_ignore_ascii_case("false"));
        Self {
            interactive: stdin_is_tty,
            agent_session,
        }
    }

    /// 非対話（エージェント）として扱うか。デーモンも hello の申告から同じ判定をする。
    pub fn is_agentic(&self) -> bool {
        !self.interactive || self.agent_session
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tty_decides_unless_agent_session_is_set() {
        assert!(!CallerInfo::new(true, None).is_agentic());
        assert!(CallerInfo::new(false, None).is_agentic());
        assert!(CallerInfo::new(true, Some("1")).is_agentic());
        assert!(!CallerInfo::new(true, Some("0")).is_agentic());
        assert!(!CallerInfo::new(true, Some("")).is_agentic());
        assert!(CallerInfo::new(false, Some("0")).is_agentic());
    }
}
