import Link from "next/link";
import { Card, EmptyState, NotConfigured, PageHeader, StatusBadge, TableWrap, btnCls, inputCls, labelCls, tdCls, thCls } from "@/components/ui";
import DebtTerms from "@/components/DebtTerms";
import DateInput from "@/components/DateInput";
import SubmitButton from "@/components/SubmitButton";
import AgingTable from "@/components/AgingTable";
import NoBusinessLineNotice from "@/components/NoBusinessLineNotice";
import PaymentHistory from "@/components/PaymentHistory";
import { buildAging } from "@/lib/aging";
import { createSettlementAction, recordReceivablePaymentAction } from "@/lib/actions";
import { getBusinessLineContext } from "@/lib/business-lines";
import { listPaymentsWithAllocations } from "@/lib/payment-allocations";
import { getCurrentProfile, getDebtByLine, listCashFunds, listPartners, listReceivables, listSettlements } from "@/lib/queries";
import { formatDate, formatVND, todayISO } from "@/lib/format";
import { BUSINESS_LINE_LABELS, isReadOnlyRole } from "@/lib/types";
import type { BusinessLineCode } from "@/lib/types";

export const dynamic = "force-dynamic";

export default async function ReceivablesPage({
  searchParams,
}: {
  searchParams: { ok?: string; error?: string };
}) {
  const ctx = await getBusinessLineContext();
  const lineFilter = ctx.mode === "LINE" ? ctx.lineId : ctx.mode === "NONE" ? null : undefined;
  const [receivables, settlements, partners, funds, profile, payments, settlementPayments, debtTotals] = await Promise.all([
    listReceivables(lineFilter),
    listSettlements(),
    listPartners(),
    listCashFunds(),
    getCurrentProfile(),
    listPaymentsWithAllocations("IN", lineFilter),
    // Không lọc ngành: dư nợ đợt chốt sổ tính theo phiếu toàn công ty.
    listPaymentsWithAllocations("IN"),
    getDebtByLine(lineFilter),
  ]);
  const configured = receivables.configured;
  const canEditTerms = ["OWNER", "ACCOUNTING"].includes(profile.data?.role ?? "");
  const readOnly = isReadOnlyRole(profile.data?.role);
  const partnerName = new Map(partners.data.map((p) => [p.id, p.name]));
  const activeFunds = funds.data.filter((f) => f.is_active);
  const hasBankFund = activeFunds.some((f) => f.kind === "BANK");
  const open = receivables.data.filter((r) => r.status === "UNPAID" || r.status === "PARTIAL");
  const totals = debtTotals.filter((row) => row.kind === "RECEIVABLE");
  const totalOutstanding = totals.reduce((sum, row) => sum + row.outstanding, 0);
  // P4b: dư nợ còn phải thu tách theo ngành (khoản chưa phân loại gom riêng).
  const lineLabelById = new Map(ctx.lines.map((l) => [l.id, BUSINESS_LINE_LABELS[l.code as BusinessLineCode] ?? l.code]));
  const lineLabel = (lineId: string | null | undefined) =>
    lineId ? (lineLabelById.get(lineId) ?? "Ngành khác") : "Chưa phân loại";
  const outstandingByLine = new Map(totals.map((row) => [row.lineId, row.outstanding]));
  const partnerSettlements = settlements.data.filter((s) => s.party_kind === "PARTNER");
  const today = todayISO();

  return (
    <>
      <PageHeader title="Phải thu đối tác" description="Được tạo tự động khi xác nhận một giao dịch ghi nợ hoặc một đơn bán hàng hoặc hàng ký gửi đã bán (BH/KG). Số tiền BH là sau giảm giá; số tiền KG dùng giá chuyển giao đã thoả thuận." />
      {!configured && <NotConfigured />}
      {ctx.mode === "NONE" && <NoBusinessLineNotice />}
      {ctx.mode === "NONE" ? null : (
      <>
      {searchParams.ok && <p className="mb-4 rounded-md bg-green-50 px-3 py-2 text-sm text-green-700">Đã lưu thành công.</p>}
      {searchParams.error === "overpayment" && (
        <p role="alert" className="mb-4 rounded-md bg-red-50 px-3 py-2 text-sm text-red-700">
          Số tiền thu vượt quá công nợ còn lại của khoản phải thu.
        </p>
      )}
      <p className="mb-4 text-sm text-sand-muted">Tổng còn phải thu: <strong>{formatVND(totalOutstanding)}</strong></p>
      <p className="mb-4 text-xs text-sand-muted">Công nợ chưa phân loại chỉ hiện ở chế độ Toàn công ty.</p>
      {outstandingByLine.size > 1 && (
        <p className="mb-4 text-sm text-sand-muted">
          Theo ngành:{" "}
          {Array.from(outstandingByLine.entries()).map(([lineId, amount], i) => (
            <span key={lineId ?? "unclassified"}>
              {i > 0 ? " • " : ""}{lineLabel(lineId)} <strong>{formatVND(amount)}</strong>
            </span>
          ))}
        </p>
      )}

      {open.length > 0 && (
        <div className="mb-4">
          <AgingTable
            title="Tiền phải thu theo thời gian quá hạn"
            partyLabel="Đối tác"
            rows={buildAging(
              open.map((r) => ({ partyId: r.partner_id, due_date: r.due_date, amount: r.amount, amount_paid: r.amount_paid })),
              partnerName,
            )}
          />
        </div>
      )}

      {receivables.data.length === 0 ? <EmptyState message="Chưa có khoản phải thu." /> : (
        <TableWrap>
          <thead><tr><th className={thCls}>Đối tác</th><th className={thCls}>Ngành</th><th className={`${thCls} text-right`}>Số tiền</th><th className={`${thCls} text-right`}>Đã thu</th><th className={`${thCls} text-right`}>Còn phải thu</th><th className={thCls}>Hạn thu</th><th className={thCls}>Trạng thái</th></tr></thead>
          <tbody>
            {receivables.data.map((r) => {
              const overdue = r.due_date && r.due_date < today && (r.status === "UNPAID" || r.status === "PARTIAL");
              return (
                <tr key={r.id} className="border-t border-sand-soft hover:bg-sand/60 transition-colors">
                  <td className={tdCls}><Link href={`/partners/${r.partner_id}`} className="font-medium text-blue-700 hover:underline">{partnerName.get(r.partner_id) ?? "—"}</Link></td>
                  <td className={tdCls}>{lineLabel(r.business_line_id)}</td>
                  <td className={`${tdCls} text-right font-mono font-medium text-sand-ink`}>{formatVND(r.amount)}</td>
                  <td className={`${tdCls} text-right font-mono text-emerald-700`}>{formatVND(r.amount_paid)}</td>
                  <td className={`${tdCls} text-right font-mono font-medium text-rose-700`}>{formatVND(Number(r.amount) - Number(r.amount_paid))}</td>
                  <td className={`${tdCls} ${overdue ? "font-semibold text-rose-600" : ""}`}>{formatDate(r.due_date)}{overdue ? " (quá hạn)" : ""}<DebtTerms debt={r} kind="RECEIVABLE" editable={canEditTerms} /></td>
                  <td className={tdCls}><StatusBadge status={r.status} /></td>
                </tr>
              );
            })}
          </tbody>
        </TableWrap>
      )}

      {!readOnly && (
      <div className="mt-6 grid gap-6 lg:grid-cols-2">
        <Card title="Ghi nhận tiền thu từ đối tác (PT)">
          <form action={recordReceivablePaymentAction} className="space-y-3">
            <div><label className={labelCls}>Khoản phải thu đang mở *</label>
              <select name="receivable_id" required className={inputCls}>
                <option value="">— Chọn —</option>
                {open.map((r) => (
                  <option key={r.id} value={r.id}>
                    {partnerName.get(r.partner_id)} — còn phải thu {formatVND(Number(r.amount) - Number(r.amount_paid))}
                  </option>
                ))}
              </select></div>
            <div className="grid grid-cols-2 gap-3">
              <div><label className={labelCls}>Số tiền *</label><input name="amount" type="number" step="1" required className={inputCls} /></div>
              <div><label className={labelCls}>Phương thức</label>
                <select name="method" className={inputCls}><option value="BANK">Chuyển khoản</option><option value="CASH">Tiền mặt</option></select></div>
            </div>
            <div><label className={labelCls}>Quỹ tiền *</label>
              <select name="fund_id" required className={inputCls}>
                <option value="">— Chọn —</option>
                {activeFunds.map((f) => (
                  <option key={f.id} value={f.id}>{f.name} — {f.kind === "CASH" ? "Tiền mặt" : "Ngân hàng"}</option>
                ))}
              </select>
              {!hasBankFund && <p className="mt-1 text-xs text-sand-muted">Chưa có tài khoản ngân hàng — thêm ở Cài đặt → Quỹ tiền.</p>}
            </div>
            <div><label className={labelCls}>Ngày thu</label><DateInput name="payment_date" className={inputCls} /></div>
            <SubmitButton className={`${btnCls} w-full`}>Ghi nhận thu tiền</SubmitButton>
          </form>
        </Card>

        <Card title="Tạo đợt chốt sổ (DS) cho một đối tác">
          <form action={createSettlementAction} className="space-y-3">
            <input type="hidden" name="party_kind" value="PARTNER" />
            <div><label className={labelCls}>Đối tác *</label>
              <select name="partner_id" required className={inputCls}>
                <option value="">— Chọn —</option>
                {partners.data.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
              </select></div>
            <div className="grid grid-cols-2 gap-3">
              <div><label className={labelCls}>Từ ngày</label><DateInput name="period_from" className={inputCls} /></div>
              <div><label className={labelCls}>Đến ngày</label><DateInput name="period_to" className={inputCls} /></div>
            </div>
            <div className="space-y-1">
              <p className={labelCls}>Các khoản phải thu chưa trả hết đưa vào đợt chốt sổ (của đối tác ở trên)</p>
              {open.map((r) => (
                <label key={r.id} className="flex items-center gap-2 text-sm">
                  <input type="checkbox" name="receivable_id" value={r.id} className="h-4 w-4" />
                  {partnerName.get(r.partner_id)} — còn phải thu {formatVND(Number(r.amount) - Number(r.amount_paid))}, hạn {formatDate(r.due_date)}
                </label>
              ))}
            </div>
            <SubmitButton className={`${btnCls} w-full`}>Tạo đợt chốt sổ</SubmitButton>
          </form>
        </Card>
      </div>
      )}

      {partnerSettlements.length > 0 && (
        <div className="mt-6">
          <h2 className="mb-3 text-sm font-semibold text-sand-ink">Các đợt chốt sổ</h2>
          <TableWrap>
            <thead><tr><th className={thCls}>Mã</th><th className={thCls}>Đối tác</th><th className={thCls}>Kỳ</th><th className={`${thCls} text-right`}>Tổng</th><th className={thCls}>Trạng thái</th></tr></thead>
            <tbody>
              {partnerSettlements.map((s) => (
                <tr key={s.id} className="border-t border-sand-soft hover:bg-sand/60 transition-colors">
                  <td className={`${tdCls} font-mono text-xs font-semibold text-sand-ink`}>{s.doc_code}</td>
                  <td className={tdCls}>{partnerName.get(s.partner_id) ?? "—"}</td>
                  <td className={tdCls}>{formatDate(s.period_from)} → {formatDate(s.period_to)}</td>
                  <td className={`${tdCls} text-right font-mono font-medium text-sand-ink`}>{formatVND(s.total_amount)}</td>
                  <td className={tdCls}><StatusBadge status={s.status} /></td>
                </tr>
              ))}
            </tbody>
          </TableWrap>
        </div>
      )}

      {/* P3: lịch sử thu tiền + phân bổ theo ngành, thu tiền đợt chốt sổ, đảo bút toán. */}
      <PaymentHistory
        kind="IN"
        partyKind="PARTNER"
        payments={payments.data}
        settlementPayments={settlementPayments.data}
        settlements={partnerSettlements}
        funds={activeFunds}
        role={profile.data?.role}
        returnTo="/receivables"
      />
      </>
      )}
    </>
  );
}
