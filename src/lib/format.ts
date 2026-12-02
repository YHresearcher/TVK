/** Số tiền VNĐ: chỉ hiện số đã nhóm nghìn, không thêm hậu tố đơn vị. */
export function formatVND(value: number | string | null | undefined): string {
  const n = Number(value ?? 0);
  // Hiển thị tròn về đồng chẵn, không hiện số lẻ sau dấu phẩy (quyết
  // của chủ cửa hàng 28/10) — chỉ làm tròn lúc hiển thị, giá trị lưu
  // trong database vẫn giữ chính xác (migration 0014).
  return n.toLocaleString("vi-VN", { maximumFractionDigits: 0 });
}

/** Số tiền USD: ký hiệu $ ở phía trước (vd $100, $3.88). */
export function formatUSD(value: number | string | null | undefined): string {
  const n = Number(value ?? 0);
  return "$" + n.toLocaleString("en-US", { maximumFractionDigits: 2 });
}

export function formatNumber(value: number | string | null | undefined): string {
  return Number(value ?? 0).toLocaleString("vi-VN");
}

// ---------------------------------------------------------------------------
// Ngày / giờ — MỘT chuẩn duy nhất cho toàn hệ thống (quyết 02/12/2026):
// ngày chỉ hiện dd/mm/yyyy, mốc thời gian hiện dd/mm/yyyy hh:mm, múi giờ
// Asia/Ho_Chi_Minh. Không dùng toLocaleDateString/toLocaleString mặc định
// (thiếu số 0 đầu, có dấu phẩy/giây, và phụ thuộc locale của trình duyệt),
// không dùng new Date("yyyy-mm-dd") để lấy ngày (chuỗi ngày-only được JS
// hiểu là UTC nửa đêm nên ở múi giờ khác sẽ lệch sang ngày hôm trước).
// ---------------------------------------------------------------------------

/** Múi giờ hiển thị duy nhất của hệ thống. */
export const VN_TIME_ZONE = "Asia/Ho_Chi_Minh";

const pad2 = (n: number) => String(n).padStart(2, "0");

/** Kiểm tra ngày theo lịch (không chỉ đúng dạng): 31/02/2026 là sai. */
function isCalendarDate(y: number, m: number, d: number): boolean {
  if (!Number.isInteger(y) || !Number.isInteger(m) || !Number.isInteger(d)) return false;
  if (m < 1 || m > 12 || d < 1 || d > 31) return false;
  const dt = new Date(Date.UTC(y, m - 1, d));
  return (
    dt.getUTCFullYear() === y && dt.getUTCMonth() === m - 1 && dt.getUTCDate() === d
  );
}

export interface CalendarDate {
  year: number;
  month: number;
  day: number;
}

/** Tách chuỗi yyyy-mm-dd thành {year, month, day}, sai dạng/sai lịch → null. */
export function parseISODate(value: string | null | undefined): CalendarDate | null {
  if (!value) return null;
  const m = String(value)
    .trim()
    .match(/^(\d{4})-(\d{1,2})-(\d{1,2})$/);
  if (!m) return null;
  const year = Number(m[1]);
  const month = Number(m[2]);
  const day = Number(m[3]);
  return isCalendarDate(year, month, day) ? { year, month, day } : null;
}

function toISODate({ year, month, day }: CalendarDate): string {
  return `${year}-${pad2(month)}-${pad2(day)}`;
}

/**
 * Nhập ngày người dùng gõ: dd/mm/yyyy (cho phép 1-2 chữ số ngày/tháng) →
 * yyyy-mm-dd để lưu/gửi server. Chuỗi yyyy-mm-dd đi qua giữ nguyên (đã
 * chuẩn hoá). Sai dạng hoặc sai lịch (vd 31/02/2026, 13/13/2026) → null —
 * KHÔNG bao giờ đoán mm/dd: 02/12/2026 luôn là ngày 2 tháng 12.
 */
export function parseDateInput(value: string | null | undefined): string | null {
  if (value === null || value === undefined) return null;
  const s = String(value).trim();
  if (!s) return null;
  const iso = parseISODate(s);
  if (iso) return toISODate(iso);
  const vn = s.match(/^(\d{1,2})\/(\d{1,2})\/(\d{4})$/);
  if (!vn) return null;
  const day = Number(vn[1]);
  const month = Number(vn[2]);
  const year = Number(vn[3]);
  return isCalendarDate(year, month, day) ? toISODate({ year, month, day }) : null;
}

/**
 * Nhập ngày + giờ người dùng gõ: dd/mm/yyyy hh:mm → { dateISO, time }.
 * Giờ có thể là hh:mm hoặc hh:mm:ss (giây bỏ qua khi hiển thị).
 */
export function parseDateTimeInput(
  value: string | null | undefined,
): { dateISO: string; time: string } | null {
  if (value === null || value === undefined) return null;
  const s = String(value).trim();
  if (!s) return null;
  const m = s.match(/^(\d{1,2})\/(\d{1,2})\/(\d{4})(?:\s+(\d{1,2}):(\d{2})(?::(\d{2}))?)?$/);
  if (!m) return null;
  const day = Number(m[1]);
  const month = Number(m[2]);
  const year = Number(m[3]);
  if (!isCalendarDate(year, month, day)) return null;
  const hh = m[4] === undefined ? 0 : Number(m[4]);
  const mm = m[5] === undefined ? 0 : Number(m[5]);
  if (hh < 0 || hh > 23 || mm < 0 || mm > 59) return null;
  return { dateISO: toISODate({ year, month, day }), time: `${pad2(hh)}:${pad2(mm)}` };
}

/** Lấy các thành phần ngày/giờ của một mốc thời gian theo giờ Việt Nam. */
function saigonParts(d: Date): {
  day: string;
  month: string;
  year: string;
  hour: string;
  minute: string;
} {
  const parts = new Intl.DateTimeFormat("en-GB", {
    timeZone: VN_TIME_ZONE,
    day: "2-digit",
    month: "2-digit",
    year: "numeric",
    hour: "2-digit",
    minute: "2-digit",
    hourCycle: "h23",
  }).formatToParts(d);
  const get = (type: Intl.DateTimeFormatPartTypes) =>
    parts.find((p) => p.type === type)?.value ?? "";
  return {
    day: get("day"),
    month: get("month"),
    year: get("year"),
    hour: get("hour"),
    minute: get("minute"),
  };
}

/**
 * Hiển thị ngày: dd/mm/yyyy (có số 0 đầu: 02/12/2026, không phải 2/12/2026).
 * Nhận yyyy-mm-dd, dd/mm/yyyy, mốc ISO có giờ, hoặc Date. Chuỗi ngày-only
 * được tách theo lịch, không qua new Date() nên không lệch múi giờ.
 */
export function formatDate(value: string | Date | null | undefined): string {
  if (!value) return "—";
  if (value instanceof Date) {
    if (Number.isNaN(value.getTime())) return "—";
    const p = saigonParts(value);
    return `${p.day}/${p.month}/${p.year}`;
  }
  const s = String(value).trim();
  if (!s) return "—";
  const iso = parseISODate(s);
  if (iso) return `${pad2(iso.day)}/${pad2(iso.month)}/${iso.year}`;
  const vn = parseDateInput(s);
  if (vn) {
    const p = parseISODate(vn);
    if (p) return `${pad2(p.day)}/${pad2(p.month)}/${p.year}`;
  }
  const d = new Date(s);
  if (Number.isNaN(d.getTime())) return s;
  const p = saigonParts(d);
  return `${p.day}/${p.month}/${p.year}`;
}

/**
 * Hiển thị mốc thời gian: dd/mm/yyyy hh:mm (giờ Việt Nam, không giây,
 * không dấu phẩy: 02/12/2026 08:28). Chuỗi ngày-only → 00:00.
 */
export function formatDateTime(value: string | Date | null | undefined): string {
  if (!value) return "—";
  if (value instanceof Date) {
    if (Number.isNaN(value.getTime())) return "—";
    const p = saigonParts(value);
    return `${p.day}/${p.month}/${p.year} ${p.hour}:${p.minute}`;
  }
  const s = String(value).trim();
  if (!s) return "—";
  const iso = parseISODate(s);
  if (iso) return `${pad2(iso.day)}/${pad2(iso.month)}/${iso.year} 00:00`;
  const d = new Date(s);
  if (Number.isNaN(d.getTime())) return s;
  const p = saigonParts(d);
  return `${p.day}/${p.month}/${p.year} ${p.hour}:${p.minute}`;
}

/**
 * Ngày hôm nay theo giờ Việt Nam, dạng yyyy-mm-dd. Trước đây dùng
 * new Date().toISOString() (giờ UTC) nên buổi sáng ở Sài Gòn (vd 08:00
 * ngày 02/12 = 01:00 UTC ngày 02/12 vẫn đúng, nhưng 00:30 ngày 02/12 =
 * 17:30 UTC ngày 01/12) sẽ trả về ngày hôm trước.
 */
export function todayISO(): string {
  return new Intl.DateTimeFormat("en-CA", {
    timeZone: VN_TIME_ZONE,
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).format(new Date());
}

/** Cộng/trừ n ngày vào một ngày yyyy-mm-dd (theo lịch, không qua múi giờ). */
export function addDaysISO(iso: string, days: number): string {
  const p = parseISODate(iso);
  if (!p) return iso;
  const dt = new Date(Date.UTC(p.year, p.month - 1, p.day + days));
  return toISODate({
    year: dt.getUTCFullYear(),
    month: dt.getUTCMonth() + 1,
    day: dt.getUTCDate(),
  });
}
