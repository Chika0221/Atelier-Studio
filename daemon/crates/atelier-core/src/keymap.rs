//! レイヤー × (row, col) → keycode のモデル。
//!
//! VIA の dynamic keymap は EEPROM 上に `layer → row → col` の順で 2 バイトずつ（ビッグエンディアン）
//! 並んでいる。根拠: vial-qmk `quantum/nvm/eeprom/nvm_dynamic_keymap.c` の
//! `nvm_dynamic_keymap_update_keycode`（"Big endian, so we can read/write EEPROM directly from host"）と、
//! vial-gui `protocol/keyboard_comm.py` の `reload_keymap`
//! （`offset = layer * rows * cols * 2 + row * cols * 2 + col * 2`）。

use thiserror::Error;

#[derive(Debug, Error, PartialEq, Eq)]
pub enum KeymapError {
    #[error("バッファの長さが合いません（期待 {expected} バイト、実際 {actual} バイト）")]
    LengthMismatch { expected: usize, actual: usize },
    #[error("範囲外です（layer={layer}, row={row}, col={col}）")]
    OutOfRange { layer: u8, row: u8, col: u8 },
}

/// キーの位置。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct KeyPos {
    pub layer: u8,
    pub row: u8,
    pub col: u8,
}

/// 全レイヤーのキーマップ。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Keymap {
    layers: u8,
    rows: u8,
    cols: u8,
    codes: Vec<u16>,
}

impl Keymap {
    /// 必要なバッファの長さ（バイト）。
    pub fn byte_len(layers: u8, rows: u8, cols: u8) -> usize {
        layers as usize * rows as usize * cols as usize * 2
    }

    /// dynamic keymap のバッファ（ビッグエンディアン）から作る。
    pub fn from_be_bytes(layers: u8, rows: u8, cols: u8, bytes: &[u8]) -> Result<Self, KeymapError> {
        let expected = Self::byte_len(layers, rows, cols);
        if bytes.len() != expected {
            return Err(KeymapError::LengthMismatch {
                expected,
                actual: bytes.len(),
            });
        }
        let codes = bytes
            .as_chunks::<2>()
            .0
            .iter()
            .map(|b| u16::from_be_bytes(*b))
            .collect();
        Ok(Self {
            layers,
            rows,
            cols,
            codes,
        })
    }

    pub fn layers(&self) -> u8 {
        self.layers
    }
    pub fn rows(&self) -> u8 {
        self.rows
    }
    pub fn cols(&self) -> u8 {
        self.cols
    }

    /// 位置が範囲内か。
    pub fn contains(&self, pos: KeyPos) -> bool {
        pos.layer < self.layers && pos.row < self.rows && pos.col < self.cols
    }

    fn index(&self, pos: KeyPos) -> Result<usize, KeymapError> {
        if !self.contains(pos) {
            return Err(KeymapError::OutOfRange {
                layer: pos.layer,
                row: pos.row,
                col: pos.col,
            });
        }
        Ok(
            (pos.layer as usize * self.rows as usize + pos.row as usize) * self.cols as usize
                + pos.col as usize,
        )
    }

    pub fn get(&self, pos: KeyPos) -> Result<u16, KeymapError> {
        Ok(self.codes[self.index(pos)?])
    }

    /// `layer → row → col` の入れ子にする（IPC で返す形）。
    pub fn to_nested(&self) -> Vec<Vec<Vec<u16>>> {
        let (rows, cols) = (self.rows as usize, self.cols as usize);
        self.codes
            .chunks(rows * cols)
            .map(|layer| layer.chunks(cols).map(|row| row.to_vec()).collect())
            .collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parse_big_endian_layout() {
        // 2 レイヤー × 1 行 × 2 列
        let bytes = [0x00, 0x04, 0x00, 0x05, 0x7C, 0x00, 0x00, 0x01];
        let km = Keymap::from_be_bytes(2, 1, 2, &bytes).unwrap();
        assert_eq!(
            km.get(KeyPos {
                layer: 0,
                row: 0,
                col: 1
            })
            .unwrap(),
            0x0005
        );
        assert_eq!(
            km.get(KeyPos {
                layer: 1,
                row: 0,
                col: 0
            })
            .unwrap(),
            0x7C00
        );
        assert_eq!(km.to_nested(), vec![vec![vec![4, 5]], vec![vec![0x7C00, 1]]]);
    }

    #[test]
    fn rejects_wrong_length_and_out_of_range() {
        assert!(matches!(
            Keymap::from_be_bytes(1, 1, 2, &[0; 3]),
            Err(KeymapError::LengthMismatch {
                expected: 4,
                actual: 3
            })
        ));
        let km = Keymap::from_be_bytes(1, 1, 2, &[0; 4]).unwrap();
        assert!(
            km.get(KeyPos {
                layer: 1,
                row: 0,
                col: 0
            })
            .is_err()
        );
        assert!(
            km.get(KeyPos {
                layer: 0,
                row: 0,
                col: 2
            })
            .is_err()
        );
    }
}
