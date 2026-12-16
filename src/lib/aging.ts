import { todayISO } from "@/lib/format";

/** Một dòng tuổi nợ đã gom theo từng đối tác / nhà cung cấp. Số tiền là phần còn phải thu/trả. */
export interface AgingRow {
  partyId: string;
  partyName: string;
  notDue: number;
  band1: number;
  band2: number;
  band3: number;
  over6: number;
  total: number;
}

export const AGING_BAND_LABELS = [
  "Chưa đến hạn",
  "Quá hạn 1–60 ngày",
  "Quá hạn 61–120 ngày",
  "Quá hạn 121–180 ngày",
  "Quá hạn trên 6 tháng",
] as const;

/** Số ngày quá hạn (âm = chưa đến hạn). Tính theo ngày, không theo giờ. */
function daysOverdue(dueDate: string | null, today: string): number {
  if (!dueDate) throw new Error("Khoản công nợ thiếu hạn thanh toán.");
  const due = Date.UTC(Number(dueDate.slice(0, 4)), Number(dueDate.slice(5, 7)) - 1, Number(dueDate.slice(8, 10)));
  const now = Date.UTC(Number(today.slice(0, 4)), Number(today.slice(5, 7)) - 1, Number(today.slice(8, 10)));
  return Math.floor((now - due) / 86400000);
}

const agingKeys = ["notDue", "band1", "band2", "band3", "over6"] as const;

export function agingBand(dueDate: string | null, today: string): number {
  const overdue = daysOverdue(dueDate, today);
  if (overdue <= 0) return 0;
  if (overdue <= 60) return 1;
  if (overdue <= 120) return 2;
  if (overdue <= 180) return 3;
  return 4;
}

export function buildAging(
  rows: { partyId: string; due_date: string | null; amount: number | string; amount_paid: number | string }[],
  nameMap: Map<string, string>,
): AgingRow[] {
  const today = todayISO();
  const byParty = new Map<string, AgingRow>();
  for (const r of rows) {
    const remaining = Number(r.amount) - Number(r.amount_paid);
    if (remaining <= 0) continue;
    let row = byParty.get(r.partyId);
    if (!row) {
      row = { partyId: r.partyId, partyName: nameMap.get(r.partyId) ?? "—", notDue: 0, band1: 0, band2: 0, band3: 0, over6: 0, total: 0 };
      byParty.set(r.partyId, row);
    }
    row[agingKeys[agingBand(r.due_date, today)]] += remaining;
    row.total += remaining;
  }
  return Array.from(byParty.values()).sort((a, b) => b.total - a.total);
}
