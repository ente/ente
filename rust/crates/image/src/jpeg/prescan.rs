use super::END_OF_IMAGE;

const LOOKAHEAD: u32 = 10;
const MAX_CODE_LENGTH: u32 = 16;
const MAX_COMPONENTS: usize = 4;
const MAX_DC_CATEGORY: u32 = 11;
const ZERO_RUN_ADVANCE: u16 = 16;
const END_OF_BLOCK_ADVANCE: u16 = 128;
const COEFFICIENTS: u32 = 64;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) struct BitPosition {
    byte: usize,
    bit: u32,
}

#[derive(Clone, Debug)]
pub(super) struct RowStart {
    pub(super) position: BitPosition,
    first_blocks: Vec<FirstBlock>,
}

#[derive(Clone, Copy, Debug)]
struct FirstBlock {
    dc_start: BitPosition,
    dc_end: BitPosition,
    dc: i32,
}

struct Component {
    blocks: usize,
    dc: usize,
    ac: usize,
}

pub(super) struct EntropyCoding {
    components: Vec<Component>,
    tables: Vec<HuffmanTable>,
    mcu_columns: u32,
    mcu_rows: u32,
}

impl EntropyCoding {
    pub(super) fn new(
        frame: &[u8],
        huffman_segments: &[&[u8]],
        scan: &[u8],
        mcu_columns: u32,
        mcu_rows: u32,
    ) -> Option<Self> {
        if *frame.first()? != 8 {
            return None;
        }
        let frame_components = usize::from(*frame.get(5)?);
        let mut slots: [[Option<HuffmanTable>; 4]; 2] = Default::default();
        for segment in huffman_segments {
            let mut rest = *segment;
            while let [class_and_slot, definition @ ..] = rest {
                let counts: [u8; 16] = definition.get(..16)?.try_into().ok()?;
                let total = counts
                    .iter()
                    .map(|&count| usize::from(count))
                    .sum::<usize>();
                let values = definition.get(16..16 + total)?;
                *slots
                    .get_mut(usize::from(class_and_slot >> 4))?
                    .get_mut(usize::from(class_and_slot & 15))? =
                    Some(HuffmanTable::new(&counts, values)?);
                rest = &definition[16 + total..];
            }
        }
        let count = usize::from(*scan.first()?);
        if count == 0
            || count > MAX_COMPONENTS
            || count != frame_components
            || scan.get(1 + 2 * count..4 + 2 * count)? != [0, 63, 0]
        {
            return None;
        }
        let mut tables = Vec::new();
        let mut indices = [[None; 4]; 2];
        let mut table = |class: usize, slot: u8| -> Option<usize> {
            let index = indices.get_mut(class)?.get_mut(usize::from(slot))?;
            if index.is_none() {
                tables.push(slots[class][usize::from(slot)].take()?);
                *index = Some(tables.len() - 1);
            }
            *index
        };
        let mut components = Vec::with_capacity(count);
        for [id, selectors] in scan[1..1 + 2 * count].as_chunks::<2>().0 {
            let frame_index =
                (0..frame_components).find(|&index| frame.get(6 + 3 * index) == Some(id))?;
            let factors = *frame.get(7 + 3 * frame_index)?;
            components.push(Component {
                blocks: if count == 1 {
                    1
                } else {
                    usize::from(factors >> 4) * usize::from(factors & 15)
                },
                dc: table(0, selectors >> 4)?,
                ac: table(1, selectors & 15)?,
            });
        }
        Some(Self {
            components,
            tables,
            mcu_columns,
            mcu_rows,
        })
    }

    pub(super) fn prescan(
        &self,
        data: &[u8],
        mut boundary: impl FnMut(usize, RowStart) -> bool,
    ) -> bool {
        self.scan_rows(data, &mut boundary).is_some()
    }

    fn scan_rows(
        &self,
        data: &[u8],
        boundary: &mut impl FnMut(usize, RowStart) -> bool,
    ) -> Option<()> {
        let mut reader = BitReader::new(data);
        let mut predictions = [0i32; MAX_COMPONENTS];
        for row in 0..self.mcu_rows as usize {
            let position = reader.position()?;
            let mut first_blocks = Vec::with_capacity(self.components.len());
            for (component, prediction) in self.components.iter().zip(&mut predictions) {
                let dc_start = reader.position()?;
                *prediction = prediction.wrapping_add(reader.dc(&self.tables[component.dc])?);
                first_blocks.push(FirstBlock {
                    dc_start,
                    dc_end: reader.position()?,
                    dc: *prediction,
                });
                reader.skip_ac(&self.tables[component.ac])?;
                for _ in 1..component.blocks {
                    self.skip_block(&mut reader, component, prediction)?;
                }
            }
            if !boundary(
                row,
                RowStart {
                    position,
                    first_blocks,
                },
            ) {
                return None;
            }
            for _ in 1..self.mcu_columns {
                for (component, prediction) in self.components.iter().zip(&mut predictions) {
                    for _ in 0..component.blocks {
                        self.skip_block(&mut reader, component, prediction)?;
                    }
                }
            }
        }
        boundary(
            self.mcu_rows as usize,
            RowStart {
                position: reader.position()?,
                first_blocks: Vec::new(),
            },
        )
        .then_some(())
    }

    #[inline(always)]
    fn skip_block(
        &self,
        reader: &mut BitReader<'_>,
        component: &Component,
        prediction: &mut i32,
    ) -> Option<()> {
        *prediction = prediction.wrapping_add(reader.dc(&self.tables[component.dc])?);
        reader.skip_ac(&self.tables[component.ac])
    }

    pub(super) fn can_restart(&self, start: &RowStart) -> bool {
        start
            .first_blocks
            .iter()
            .zip(&self.components)
            .all(|(first, component)| self.tables[component.dc].encode(first.dc).is_some())
    }

    pub(super) fn band_jpeg(
        &self,
        header: &[u8],
        data: &[u8],
        start: &RowStart,
        end: BitPosition,
    ) -> Option<Vec<u8>> {
        let entropy_bytes = end.byte.checked_sub(start.position.byte)?;
        let mut bytes = Vec::new();
        bytes
            .try_reserve_exact(header.len() + 2 * entropy_bytes + 64 + END_OF_IMAGE.len())
            .ok()?;
        bytes.extend_from_slice(header);
        let mut writer = BitWriter {
            bytes,
            buffer: 0,
            bits: 0,
        };
        for (index, (component, first)) in
            self.components.iter().zip(&start.first_blocks).enumerate()
        {
            let (code, length) = self.tables[component.dc].encode(first.dc)?;
            writer.put(code, length);
            let next = start
                .first_blocks
                .get(index + 1)
                .map_or(end, |next| next.dc_start);
            writer.copy(data, first.dc_end, next);
        }
        let mut bytes = writer.finish();
        bytes.extend_from_slice(END_OF_IMAGE);
        Some(bytes)
    }
}

struct HuffmanTable {
    lookup: Box<[u16]>,
    steps: Box<[u16]>,
    max_code: [i32; MAX_CODE_LENGTH as usize + 1],
    offset: [i32; MAX_CODE_LENGTH as usize + 1],
    values: Vec<u8>,
    codes: [Option<(u32, u32)>; MAX_DC_CATEGORY as usize + 1],
}

impl HuffmanTable {
    fn new(counts: &[u8; 16], values: &[u8]) -> Option<Self> {
        let mut lookup = vec![0; 1 << LOOKAHEAD].into_boxed_slice();
        let mut steps = vec![0; 1 << LOOKAHEAD].into_boxed_slice();
        let mut max_code = [-1; MAX_CODE_LENGTH as usize + 1];
        let mut offset = [0; MAX_CODE_LENGTH as usize + 1];
        let mut codes = [None; MAX_DC_CATEGORY as usize + 1];
        let mut code = 0u32;
        let mut index = 0;
        for length in 1..=MAX_CODE_LENGTH {
            let count = usize::from(counts[length as usize - 1]);
            offset[length as usize] = index as i32 - code as i32;
            for &symbol in values.get(index..index + count)? {
                if code >= 1 << length {
                    return None;
                }
                if length <= LOOKAHEAD {
                    let shift = LOOKAHEAD - length;
                    let first = (code << shift) as usize;
                    lookup[first..first + (1 << shift)]
                        .fill((length << 8) as u16 | u16::from(symbol));
                    steps[first..first + (1 << shift)].fill(ac_step(length, symbol));
                }
                if let Some(slot) = codes.get_mut(usize::from(symbol))
                    && slot.is_none()
                {
                    *slot = Some((code, length));
                }
                code += 1;
            }
            if count > 0 {
                max_code[length as usize] = code as i32 - 1;
            }
            index += count;
            code <<= 1;
        }
        Some(Self {
            lookup,
            steps,
            max_code,
            offset,
            values: values.to_vec(),
            codes,
        })
    }

    #[inline(always)]
    fn decode(&self, buffer: u64) -> Option<(u32, u32)> {
        let entry = self.lookup[(buffer >> (64 - LOOKAHEAD)) as usize];
        if entry != 0 {
            return Some((u32::from(entry >> 8), u32::from(entry & 0xff)));
        }
        self.decode_long(buffer)
    }

    #[inline(always)]
    fn step(&self, buffer: u64) -> Option<u16> {
        let step = self.steps[(buffer >> (64 - LOOKAHEAD)) as usize];
        if step != 0 {
            return Some(step);
        }
        let (length, symbol) = self.decode_long(buffer)?;
        Some(ac_step(length, symbol as u8))
    }

    #[inline(never)]
    fn decode_long(&self, buffer: u64) -> Option<(u32, u32)> {
        (LOOKAHEAD + 1..=MAX_CODE_LENGTH).find_map(|length| {
            let code = (buffer >> (64 - length)) as i32;
            (code <= self.max_code[length as usize]).then(|| {
                let symbol = self.values[(code + self.offset[length as usize]) as usize];
                (length, u32::from(symbol))
            })
        })
    }

    fn encode(&self, value: i32) -> Option<(u32, u32)> {
        let category = 32 - value.unsigned_abs().leading_zeros();
        let (code, length) = (*self.codes.get(category as usize)?)?;
        let extra = (if value < 0 { value - 1 } else { value }) as u32 & ((1 << category) - 1);
        Some(((code << category) | extra, length + category))
    }
}

fn ac_step(length: u32, symbol: u8) -> u16 {
    let run = u16::from(symbol >> 4);
    let size = u16::from(symbol & 15);
    let advance = match (run, size) {
        (15, 0) => ZERO_RUN_ADVANCE,
        (_, 0) => END_OF_BLOCK_ADVANCE,
        _ => run + 1,
    };
    (advance << 8) | (length as u16 + size)
}

struct BitReader<'a> {
    data: &'a [u8],
    next: usize,
    buffer: u64,
    bits: u32,
    padding: u32,
}

impl<'a> BitReader<'a> {
    fn new(data: &'a [u8]) -> Self {
        Self {
            data,
            next: 0,
            buffer: 0,
            bits: 0,
            padding: 0,
        }
    }

    #[inline(always)]
    fn refill(&mut self) {
        if self.bits > 32 {
            return;
        }
        if let Some(&[a, b, c, d]) = self.data.get(self.next..self.next + 4) {
            let word = u32::from_be_bytes([a, b, c, d]);
            if !has_ff(word) {
                self.buffer |= u64::from(word) << (32 - self.bits);
                self.bits += 32;
                self.next += 4;
                return;
            }
        }
        self.refill_bytes();
    }

    #[inline(never)]
    fn refill_bytes(&mut self) {
        while self.bits <= 56 {
            let byte = match (self.data.get(self.next), self.data.get(self.next + 1)) {
                (Some(0xff), Some(0x00)) => {
                    self.next += 2;
                    0xff
                }
                (Some(0xff), _) | (None, _) => {
                    self.padding += 8;
                    0
                }
                (Some(&byte), _) => {
                    self.next += 1;
                    byte
                }
            };
            self.buffer |= u64::from(byte) << (56 - self.bits);
            self.bits += 8;
        }
    }

    #[inline(always)]
    fn consume(&mut self, count: u32) {
        self.buffer <<= count;
        self.bits -= count;
    }

    #[inline(always)]
    fn dc(&mut self, table: &HuffmanTable) -> Option<i32> {
        self.refill();
        let (length, category) = table.decode(self.buffer)?;
        self.consume(length);
        if category == 0 {
            return Some(0);
        }
        if category > MAX_DC_CATEGORY {
            return None;
        }
        let bits = (self.buffer >> (64 - category)) as i32;
        self.consume(category);
        Some(if bits < 1 << (category - 1) {
            bits - (1 << category) + 1
        } else {
            bits
        })
    }

    #[inline(always)]
    fn skip_ac(&mut self, table: &HuffmanTable) -> Option<()> {
        let mut position = 1;
        while position < COEFFICIENTS {
            self.refill();
            let step = table.step(self.buffer)?;
            self.consume(u32::from(step & 0xff));
            position += u32::from(step >> 8);
        }
        (position == COEFFICIENTS || position > u32::from(END_OF_BLOCK_ADVANCE)).then_some(())
    }

    fn position(&self) -> Option<BitPosition> {
        let unread = self.bits.checked_sub(self.padding)?;
        let mut byte = self.next;
        for _ in 0..unread.div_ceil(8) {
            byte -= 1;
            if byte > 0 && self.data[byte] == 0 && self.data[byte - 1] == 0xff {
                byte -= 1;
            }
        }
        Some(BitPosition {
            byte,
            bit: (8 - unread % 8) % 8,
        })
    }
}

struct BitWriter {
    bytes: Vec<u8>,
    buffer: u64,
    bits: u32,
}

impl BitWriter {
    #[inline(always)]
    fn put(&mut self, value: u32, count: u32) {
        self.buffer = (self.buffer << count) | (u64::from(value) & ((1 << count) - 1));
        self.bits += count;
        if self.bits >= 32 {
            self.bits -= 32;
            let word = (self.buffer >> self.bits) as u32;
            if has_ff(word) {
                for byte in word.to_be_bytes() {
                    self.push(byte);
                }
            } else {
                self.bytes.extend_from_slice(&word.to_be_bytes());
            }
        }
    }

    fn push(&mut self, byte: u8) {
        self.bytes.push(byte);
        if byte == 0xff {
            self.bytes.push(0);
        }
    }

    fn copy(&mut self, data: &[u8], from: BitPosition, to: BitPosition) {
        if from.byte == to.byte {
            if to.bit > from.bit {
                self.put(
                    u32::from(data[from.byte]) >> (8 - to.bit),
                    to.bit - from.bit,
                );
            }
            return;
        }
        self.put(u32::from(data[from.byte]), 8 - from.bit);
        let mut index = next_byte(data, from.byte);
        while index < to.byte {
            if index + 4 <= to.byte {
                let word = u32::from_be_bytes([
                    data[index],
                    data[index + 1],
                    data[index + 2],
                    data[index + 3],
                ]);
                if !has_ff(word) {
                    self.put(word, 32);
                    index += 4;
                    continue;
                }
            }
            self.put(u32::from(data[index]), 8);
            index = next_byte(data, index);
        }
        if to.bit > 0 {
            self.put(u32::from(data[to.byte]) >> (8 - to.bit), to.bit);
        }
    }

    fn finish(mut self) -> Vec<u8> {
        let padding = (8 - self.bits % 8) % 8;
        self.put((1 << padding) - 1, padding);
        while self.bits >= 8 {
            self.bits -= 8;
            self.push((self.buffer >> self.bits) as u8);
        }
        self.bytes
    }
}

fn next_byte(data: &[u8], index: usize) -> usize {
    index + 1 + usize::from(data[index] == 0xff)
}

fn has_ff(word: u32) -> bool {
    (!word).wrapping_sub(0x0101_0101) & word & 0x8080_8080 != 0
}
