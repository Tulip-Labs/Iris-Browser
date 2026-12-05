package cft

import "core:hash"

/// CRC-32 (the zip's) of data, continuing from crc (0 to start)
crc32_update :: proc(crc: u32, data: []u8) -> u32 {
	return hash.crc32(data, crc)
}
