import Link from "next/link";
import { Card, EmptyState, NotConfigured, PageHeader, StatusBadge, TableWrap, tdCls, thCls } from "@/components/ui";
import DocDetailDialog from "@/components/DocDetailDialog";
import { getBusinessLineContext } from "@/lib/business-lines";
import {
  CONSIGNMENT_GOOD_STATUS_LABELS,
  getPartnerConsignmentGoods,
  getPartnerDetail,
  getPartnerReceivableDocs,
  type ConsignmentGoodStatus,
} from "@/lib/queries";
import { formatDate, formatNumber, formatVND } from "@/lib/format";
import { PARTNER_KIND_LABELS } from "@/lib/types";

export const dynamic = "force-dynamic";

const CONSIGNMENT_STATUS_COLORS: Record<ConsignmentGoodStatus, string> = {
  UNSOLD: "bg-amber-100 text-amber-700",
  PARTIAL: "bg-sky-100 text-sky-700",
  SOLD_OUT: "bg-green-100 text-green-700",
  RETURNED: "bg-sand-soft text-sand-muted",
};

function ConsignmentStatusBadge({ status }: { status: ConsignmentGoodStatus }) {
  return (
    <span className={`inline-flex rounded-full px-2 py-0.5 text-xs font-medium ${CONSIGNMENT_STATUS_COLORS[status]}`}>
      {CONSIGNMENT_GOOD_STATUS_LABELS[status]}
    </span>
  );
}

function StatBox({ label, value, sub }: { label: string; value: string; sub: string }) {
  return (
    <div className="rounded-xl border border-sand-border bg-sand-card p-4">
      <p className="text-xs font-medium uppercase tracking-wide text-sand-muted">{label}</p>
      <p className="mt-1 text-xl font-bold text-sand-ink">{value}</p>
      <p className="mt-0.5 text-xs text-sand-muted">{sub}</p>
    </div>
  );
}

export default async function PartnerDetailPage({
  params,
  searchParams,
}: {
  params: { id: string };
  searchParams?: { line?: string };
}) {
  // P5: lọc các bảng đối soát / phải thu / hàng ký gửi theo ngành qua
  // ?line= (ALL / mã ngành). Mã lạ -> về ALL. Ngành lấy từ DB qua
  // listBusinessLines() (không tin mã do trình duyệt gửi để tra cứu).
  const ctx = await getBusinessLineContext();
  const lines = ctx.lines;
  const requestedLine = searchParams?.line;
  const selectedLine = requestedLine === "ALL" && ctx.canSeeAll
    ? null
    : lines.find((line) => line.code === requestedLine) ?? lines.find((line) => line.code === ctx.code) ?? null;
  const lineFilter = ctx.mode === "NONE" ? null : selectedLine?.id;
  const [detail, consignmentGoods, receivableDocs] = await Promise.all([
    getPartnerDetail(params.id, lineFilter),
    getPartnerConsignmentGoods(params.id, lineFilter),
    getPartnerReceivableDocs(params.id),
  ]);
  const { partner, consignment, receivables, invoices, stats } = detail.data;

  if (!detail.configured) {
    return (
      <>
        <PageHeader title="Chi tiết đối tác" description="Hồ sơ và thống kê của đối tác." />
        <NotConfigured />
      </>
    );
  }
  if (!partner) {
    return (
      <>
        <PageHeader title="Chi tiết đối tác" description="Hồ sơ và thống kê của đối tác." />
        <EmptyState message="Không tìm thấy đối tác." />
        <p className="mt-4 text-sm"><Link href="/partners" className="font-medium text-blue-700 hover:underline">← Quay lại danh sách đối tác</Link></p>
      </>
    );
  }

  const sent = Number(consignment?.qty_sent ?? 0);
  const consumed = Number(consignment?.qty_consumed ?? 0);
  const returned = Number(consignment?.qty_returned ?? 0);
  const still = Number(consignment?.qty_still_at_partner ?? 0);
  const adjusted = Number(consignment?.qty_adjusted ?? 0);
  const balanced = sent + adjusted === consumed + returned + still;

  // Mỗi phiếu/chứng từ chỉ hiện một lần ở dòng tóm tắt phía trên bảng —
  // bảng phía dưới không lặp lại cột phiếu/chứng từ/hoá đơn theo từng dòng.
  const distinctSlips: { id: string; code: string; date: string | null }[] = [];
  for (const g of consignmentGoods) {
    if (g.slip_id && g.slip_code && !distinctSlips.some((s) => s.id === g.slip_id)) {
      distinctSlips.push({ id: g.slip_id, code: g.slip_code, date: g.slip_date });
    }
  }
  const distinctDocs: { id: string; code: string; date: string | null }[] = [];
  const distinctInvoices: { id: string; number: string; date: string }[] = [];
  for (const r of receivables) {
    const info = receivableDocs.get(String(r.id));
    if (!info) continue;
    if (info.docId && info.docCode && !distinctDocs.some((d) => d.id === info.docId)) {
      distinctDocs.push({ id: info.docId, code: info.docCode, date: info.docDate });
    }
    for (const inv of info.invoices) {
      if (!distinctInvoices.some((x) => x.id === inv.id)) distinctInvoices.push(inv);
    }
  }

  return (
    <>
      <PageHeader title={partner.name} description="Hồ sơ và thống kê của đối tác — bấm tên đối tác ở bất kỳ bảng nào để mở trang này." />
      <p className="mb-4 text-sm"><Link href="/partners" className="font-medium text-blue-700 hover:underline">← Quay lại danh sách đối tác</Link></p>

      <div className="mb-4 flex flex-wrap items-center gap-2">
        <span className="text-xs font-medium uppercase tracking-wide text-sand-muted">Ngành hàng:</span>
        {ctx.canSeeAll && <Link
          href={`/partners/${params.id}?line=ALL`}
          className={
            !selectedLine
              ? "touch-control inline-flex items-center rounded-full bg-sand-brand px-3 py-1 text-xs font-medium text-white"
              : "touch-control inline-flex items-center rounded-full border border-sand-border px-3 py-1 text-xs text-sand-muted hover:bg-sand"
          }
        >
          Toàn công ty
        </Link>}
        {lines.map((l) => (
          <Link
            key={l.id}
            href={`/partners/${params.id}?line=${l.code}`}
            className={
              selectedLine?.id === l.id
                ? "touch-control inline-flex items-center rounded-full bg-sand-brand px-3 py-1 text-xs font-medium text-white"
                : "touch-control inline-flex items-center rounded-full border border-sand-border px-3 py-1 text-xs text-sand-muted hover:bg-sand"
            }
          >
            {l.name}
          </Link>
        ))}
        {selectedLine && (
          <span className="text-xs text-sand-muted">
            Đang lọc theo ngành {selectedLine.name} — các bảng đối soát, phải thu và hàng ký gửi chỉ hiện số của ngành này.
          </span>
        )}
      </div>

      <div className="mb-6 grid gap-4 sm:grid-cols-2 lg:grid-cols-5">
        <StatBox label="Số dư còn phải thu" value={formatVND(stats.outstanding)} sub="Đối tác còn nợ TVK" />
        <StatBox label="Đã thanh toán" value={formatVND(stats.totalPaid)} sub="Tổng tiền đã thu" />
        <StatBox label="Hoá đơn đã xuất" value={formatNumber(stats.invoiceCount)} sub="Hoá đơn đang hiệu lực" />
        <StatBox label="Giá trị hoá đơn" value={formatVND(stats.invoiceTotal)} sub="Tổng tiền hoá đơn đang hiệu lực" />
        <StatBox label="Hàng còn ở đối tác" value={formatNumber(stats.stillAtPartner)} sub="Số đơn vị đang ở chỗ đối tác" />
      </div>

      <div className="space-y-6">
        <p className="text-xs text-sand-muted">Công nợ chưa phân loại chỉ hiện ở chế độ Toàn công ty.</p>
        <Card title="Hồ sơ đối tác">
          <dl className="grid gap-3 text-sm sm:grid-cols-2 lg:grid-cols-3">
            <div><dt className="text-sand-muted">Loại</dt><dd className="font-medium">{PARTNER_KIND_LABELS[partner.partner_kind] ?? partner.partner_kind}</dd></div>
            <div><dt className="text-sand-muted">Người liên hệ</dt><dd className="font-medium">{partner.contact_name ?? "—"}</dd></div>
            <div><dt className="text-sand-muted">Điện thoại</dt><dd className="font-medium">{partner.phone ?? "—"}</dd></div>
            <div><dt className="text-sand-muted">Email</dt><dd className="font-medium">{partner.email ?? "—"}</dd></div>
            <div><dt className="text-sand-muted">Mã số thuế</dt><dd className="font-medium">{partner.tax_code ?? "—"}</dd></div>
            <div><dt className="text-sand-muted">Địa chỉ</dt><dd className="font-medium">{partner.address ?? "—"}</dd></div>
            <div><dt className="text-sand-muted">Số ngày thanh toán</dt><dd className="font-medium">{partner.payment_days}</dd></div>
            <div><dt className="text-sand-muted">Hạn mức tín dụng</dt><dd className="font-medium">{formatVND(partner.credit_limit)}</dd></div>
            <div><dt className="text-sand-muted">Hạn mức ký gửi</dt><dd className="font-medium">{formatVND(partner.consignment_limit)}</dd></div>
          </dl>
          {partner.notes && <p className="mt-3 text-sm text-sand-muted">Ghi chú: {partner.notes}</p>}
        </Card>

        <Card title="Đối chiếu hàng gửi đối tác (số đã gửi + điều chỉnh phải bằng số đã bán + đã trả lại + còn giữ)">
          <TableWrap>
            <thead><tr><th className={thCls}>Đã gửi</th><th className={thCls}>Điều chỉnh</th><th className={thCls}>Đã bán</th><th className={thCls}>Đã trả</th><th className={thCls}>Còn giữ</th><th className={thCls}>Kiểm tra</th></tr></thead>
            <tbody>
              <tr className="border-t border-sand-soft">
                <td className={tdCls}>{formatNumber(sent)}</td>
                <td className={tdCls}>{formatNumber(adjusted)}</td>
                <td className={tdCls}>{formatNumber(consumed)}</td>
                <td className={tdCls}>{formatNumber(returned)}</td>
                <td className={tdCls}>{formatNumber(still)}</td>
                <td className={`${tdCls} ${balanced ? "text-green-600" : "font-semibold text-red-600"}`}>{balanced ? "Khớp" : "LỆCH"}</td>
              </tr>
            </tbody>
          </TableWrap>
        </Card>

        <Card title="Hàng hóa đang ký gửi theo lô">
          {consignmentGoods.length === 0 ? <EmptyState message="Chưa có hàng hóa nào được gửi ký gửi cho đối tác này." /> : (
            <>
              <p className="mb-3 text-sm text-sand-muted">
                {[
                  `Tổng ${consignmentGoods.length} lô`,
                  ...(["UNSOLD", "PARTIAL", "SOLD_OUT", "RETURNED"] as ConsignmentGoodStatus[])
                    .map((s) => {
                      const n = consignmentGoods.filter((g) => g.status === s).length;
                      return n > 0 ? `${n} lô ${CONSIGNMENT_GOOD_STATUS_LABELS[s].toLowerCase()}` : null;
                    })
                    .filter((x): x is string => x !== null),
                ].join(" · ")}
                .
              </p>
              {distinctSlips.length > 0 && (
                <p className="mb-3 text-sm text-sand-muted">
                  Phiếu gửi:{" "}
                  {distinctSlips.map((s, i) => (
                    <span key={s.id}>
                      {i > 0 && " · "}
                      <DocDetailDialog kind="SLIP" id={s.id} label={s.code} />
                      {s.date && ` (${formatDate(s.date)})`}
                    </span>
                  ))}
                </p>
              )}
              <TableWrap>
                <thead><tr><th className={thCls}>Lô</th><th className={thCls}>Mã hàng</th><th className={thCls}>Sản phẩm</th><th className={thCls}>Đã gửi</th><th className={thCls}>Đã bán</th><th className={thCls}>Đã trả</th><th className={thCls}>Còn giữ</th><th className={thCls}>Trạng thái</th></tr></thead>
                <tbody>
                  {consignmentGoods.map((g) => (
                    <tr key={g.batch_id} className="border-t border-sand-soft">
                      <td className={tdCls}>{g.batch_code}</td>
                      <td className={tdCls}>{g.sku}</td>
                      <td className={tdCls}>{g.product_name}</td>
                      <td className={tdCls}>{formatNumber(g.sent)}</td>
                      <td className={tdCls}>{formatNumber(g.consumed)}</td>
                      <td className={tdCls}>{formatNumber(g.returned)}</td>
                      <td className={`${tdCls} font-medium`}>{formatNumber(g.still)}</td>
                      <td className={tdCls}><ConsignmentStatusBadge status={g.status} /></td>
                    </tr>
                  ))}
                </tbody>
              </TableWrap>
              <p className="mt-2 text-xs leading-relaxed text-sand-muted">
                Đã bán là số lượng đối tác đã bán theo báo cáo đã xác nhận. Lô đã bán hết hoặc đã trả hết vẫn hiện để đối chiếu đủ lịch sử ký gửi.
              </p>
            </>
          )}
        </Card>

        <Card title="Khoản phải thu">
          {receivables.length === 0 ? <EmptyState message="Chưa có khoản phải thu." /> : (
            <>
            {(distinctDocs.length > 0 || distinctInvoices.length > 0) && (
              <p className="mb-3 text-sm text-sand-muted">
                {distinctDocs.length > 0 && (
                  <>
                    Chứng từ:{" "}
                    {distinctDocs.map((d, i) => (
                      <span key={d.id}>
                        {i > 0 && " · "}
                        <DocDetailDialog kind="DOC" id={d.id} label={d.code} />
                        {d.date && ` (${formatDate(d.date)})`}
                      </span>
                    ))}
                  </>
                )}
                {distinctInvoices.length > 0 ? (
                  <>
                    {" · "}Hoá đơn:{" "}
                    {distinctInvoices.map((inv, i) => (
                      <span key={inv.id}>
                        {i > 0 && " · "}
                        <DocDetailDialog kind="INV" id={inv.id} label={inv.number} />
                        {` (${formatDate(inv.date)})`}
                      </span>
                    ))}
                  </>
                ) : (
                  <>{" · "}Hoá đơn: chưa xuất</>
                )}
              </p>
            )}
            <TableWrap>
              <thead><tr><th className={thCls}>Số tiền</th><th className={thCls}>Đã thu</th><th className={thCls}>Còn phải thu</th><th className={thCls}>Hạn thu</th><th className={thCls}>Trạng thái</th></tr></thead>
              <tbody>
                {receivables.map((r) => (
                  <tr key={r.id} className="border-t border-sand-soft">
                    <td className={tdCls}>{formatVND(r.amount)}</td>
                    <td className={tdCls}>{formatVND(r.amount_paid)}</td>
                    <td className={`${tdCls} font-medium`}>{formatVND(Number(r.amount) - Number(r.amount_paid))}</td>
                    <td className={tdCls}>{formatDate(r.due_date)}</td>
                    <td className={tdCls}><StatusBadge status={r.status} /></td>
                  </tr>
                ))}
              </tbody>
            </TableWrap>
            </>
          )}
        </Card>

        <Card title="Hoá đơn GTGT đã xuất">
          {invoices.length === 0 ? <EmptyState message="Chưa có hoá đơn." /> : (
            <>
              <TableWrap>
                <thead><tr><th className={thCls}>Số hoá đơn</th><th className={thCls}>Ký hiệu</th><th className={thCls}>Ngày</th><th className={thCls}>Giá trị</th><th className={thCls}>Trạng thái</th></tr></thead>
                <tbody>
                  {invoices.map((inv) => (
                    <tr key={inv.id} className="border-t border-sand-soft">
                      <td className={tdCls}>
                        <DocDetailDialog kind="INV" id={inv.id} label={inv.invoice_no} />
                      </td>
                      <td className={tdCls}>{inv.symbol}</td>
                      <td className={tdCls}>{formatDate(inv.invoice_date)}</td>
                      <td className={tdCls}>{formatVND(inv.total_amount)}</td>
                      <td className={tdCls}><StatusBadge status={inv.status} /></td>
                    </tr>
                  ))}
                </tbody>
              </TableWrap>
              <p className="mt-2 text-xs text-sand-muted">Số lượng và giá trị hoá đơn ở phần thống kê chỉ tính hoá đơn đang hiệu lực — hoá đơn đã huỷ không tính.</p>
            </>
          )}
        </Card>
      </div>
    </>
  );
}
