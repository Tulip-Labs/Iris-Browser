// Dates, as the chat shows them: a day (TODAY, YESTERDAY, MON 23 NOV, 23 NOV
// 2025) between messages, a clock time (14:05) on each, and "ago" for lists.
// Times are unix seconds, kept as they happened (UTC); the day a moment
// belongs to is the person's own: the local zone, from the C library.
package iris

import "core:c/libc"
import "core:fmt"
import "core:testing"

@(private="file") MONTHS := [12]string{"JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"}
@(private="file") WEEKDAYS := [7]string{"SUN", "MON", "TUE", "WED", "THU", "FRI", "SAT"}

/// a moment broken into the person's calendar
Civil :: struct {
	year, month, day: int, // month 1..12
	hour, minute:     int,
	weekday:          int, // 0 is Sunday
	ordinal:          int, // days since 1970-01-01 in this zone, to compare days
}

/// the zone offset in minutes east of UTC, for tests (set to nil to use the machine's zone).
/// One per thread: the tests run side by side, and one test's zone must not
/// move the days of another's.
@(thread_local) date_zone_override: Maybe(int)

civil_of :: proc(at: i64) -> Civil {
	if off, ok := date_zone_override.?; ok do return civil_from_utc(at + i64(off) * 60)
	t := libc.time_t(at)
	tm := libc.localtime(&t)
	if tm == nil do return civil_from_utc(at)
	// the zone's offset on that day: local broken-down time read back as UTC
	return civil_from_utc(at + i64(tm.tm_gmtoff))
}

/// civil date of a unix time already shifted into the zone (days from civil,
/// Howard Hinnant's algorithm)
civil_from_utc :: proc(s: i64) -> Civil {
	days := s >= 0 ? s / 86400 : -((-s + 86399) / 86400)
	rem := s - days * 86400
	z := days + 719468
	era := (z >= 0 ? z : z - 146096) / 146097
	doe := z - era * 146097
	yoe := (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
	y := yoe + era * 400
	doy := doe - (365 * yoe + yoe / 4 - yoe / 100)
	mp := (5 * doy + 2) / 153
	d := doy - (153 * mp + 2) / 5 + 1
	m := mp < 10 ? mp + 3 : mp - 9
	if m <= 2 do y += 1
	wd := int(((days % 7) + 11) % 7) // 1970-01-01 was a Thursday
	return {year = int(y), month = int(m), day = int(d), hour = int(rem / 3600), minute = int(rem % 3600 / 60), weekday = wd, ordinal = int(days)}
}

/// 14:05
clock_label :: proc(at: i64, allocator := context.temp_allocator) -> string {
	if at <= 0 do return ""
	c := civil_of(at)
	return fmt.aprintf("%02d:%02d", c.hour, c.minute, allocator = allocator)
}

/// TODAY, YESTERDAY, MON 23 NOV (this year), or 23 NOV 2025
day_label :: proc(at, now: i64, allocator := context.temp_allocator) -> string {
	if at <= 0 do return ""
	c, n := civil_of(at), civil_of(now)
	switch n.ordinal - c.ordinal {
	case 0: return "TODAY"
	case 1: return "YESTERDAY"
	}
	if c.year == n.year do return fmt.aprintf("%s %d %s", WEEKDAYS[c.weekday], c.day, MONTHS[c.month - 1], allocator = allocator)
	return fmt.aprintf("%d %s %d", c.day, MONTHS[c.month - 1], c.year, allocator = allocator)
}

/// is this message on another day than the one before it
day_changed :: proc(prev, at: i64) -> bool {
	if at <= 0 do return false
	if prev <= 0 do return true
	return civil_of(prev).ordinal != civil_of(at).ordinal
}

/// "now", "5 min", "3 h", "2 d", or the day, for lists
ago_label :: proc(at, now: i64, allocator := context.temp_allocator) -> string {
	if at <= 0 do return ""
	d := now - at
	switch {
	case d < 60: return "now"
	case d < 3600: return fmt.aprintf("%d min", d / 60, allocator = allocator)
	case d < 86400: return fmt.aprintf("%d h", d / 3600, allocator = allocator)
	case d < 7 * 86400: return fmt.aprintf("%d d", d / 86400, allocator = allocator)
	}
	return day_label(at, now, allocator)
}

@(test) test_civil :: proc(t: ^testing.T) {
	date_zone_override = 0
	defer date_zone_override = nil
	c := civil_of(0)
	testing.expect_value(t, c.year, 1970)
	testing.expect_value(t, c.month, 1)
	testing.expect_value(t, c.day, 1)
	testing.expect_value(t, c.weekday, 4) // Thursday
	// 2026-12-01 14:05:00 UTC, a Tuesday
	c = civil_of(1796133900)
	testing.expect_value(t, c.year, 2026)
	testing.expect_value(t, c.month, 12)
	testing.expect_value(t, c.day, 1)
	testing.expect_value(t, c.hour, 14)
	testing.expect_value(t, c.minute, 5)
	testing.expect_value(t, c.weekday, 2)
	// 2024-02-29 is a Thursday: the leap day
	c = civil_of(1709164800)
	testing.expect_value(t, c.month, 2)
	testing.expect_value(t, c.day, 29)
	testing.expect_value(t, c.weekday, 4)
	// before 1970
	c = civil_of(-86400)
	testing.expect_value(t, c.year, 1969)
	testing.expect_value(t, c.month, 12)
	testing.expect_value(t, c.day, 31)
}

@(test) test_day_labels :: proc(t: ^testing.T) {
	date_zone_override = 0
	defer date_zone_override = nil
	now := i64(1796133900) // 2026-12-01 14:05 UTC
	testing.expect_value(t, day_label(now - 3600, now), "TODAY")
	testing.expect_value(t, day_label(now - 86400, now), "YESTERDAY")
	testing.expect_value(t, day_label(now - 3 * 86400, now), "SAT 28 NOV")
	testing.expect_value(t, day_label(now - 400 * 86400, now), "27 OCT 2025")
	testing.expect_value(t, clock_label(now), "14:05")
	testing.expect_value(t, ago_label(now - 30, now), "now")
	testing.expect_value(t, ago_label(now - 7200, now), "2 h")
	testing.expect(t, day_changed(0, now))
	testing.expect(t, !day_changed(now - 60, now))
	testing.expect(t, day_changed(now - 86400, now))
	// the person's own midnight: UTC+2 puts 23:30 UTC on the next day
	date_zone_override = 120
	testing.expect(t, day_changed(1796133900 - 14 * 3600, 1796133900 + 10 * 3600))
}
