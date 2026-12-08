"use client";

import { useEffect, useState } from "react";

/**
 * Tóm tắt tiền phải trả theo thời gian thực trên form phiếu mua dịch vụ
 * (DV, 0038). Đọc trực tiếp các ô qty / unit_price / vat_rate /
 * adjustment_amount trong cùng form (lắng nghe input + change nên dòng
 * thêm/xoá sau vẫn tính đúng), không giữ state riêng về dòng.
 *
 * Trước-thuế = sum(qty * unit_price); VAT = ROUND(trước-thuế *
 * vat_rate / 100, 2); tổng = trước-thuế + VAT − giảm trừ — cùng công
 * thức confirm_service_purchase (migration 0038). Khoản giảm trừ ghi
 * riêng (vd giảm thuế NQ 204), không bóp đơn giá dòng.
 */
export default function ServiceVatSummary() {
  const [totals, setTotals] = useState({ beforeTax: 0, vat: 0, adjustment: 0, total: 0, rate: 8 });

  useEffect(() => {
    const host = document.querySelector("[data-service-vat-summary]");
    const form = host?.closest("form");
    if (!form) return;
    const compute = () => {
      const qtys = Array.from(form.querySelectorAll<HTMLInputElement>('input[name="qty"]'));
      const prices = Array.from(form.querySelectorAll<HTMLInputElement>('input[name="unit_price"]'));
      let beforeTax = 0;
      qtys.forEach((q, i) => {
        const qty = Number(q.value) || 0;
        const price = Number(prices[i]?.value) || 0;
        if (qty > 0 && price >= 0) beforeTax += qty * price;
      });
      const rateRaw = form.querySelector<HTMLInputElement>('input[name="vat_rate"]')?.value;
      const rate = rateRaw === "" || rateRaw === undefined ? 8 : Number(rateRaw) || 0;
      const vat = Math.round(beforeTax * rate) / 100;
      const adjRaw = form.querySelector<HTMLInputElement>('input[name="adjustment_amount"]')?.value;
      // Giảm trừ không vượt quá tổng trước giảm — cùng giới hạn RPC
      // confirm_service_purchase (giảm trừ ≤ trước-thuế + VAT, tổng > 0).
      // Nhờ đó form trống (trước-thuế + VAT = 0) luôn hiện Giảm trừ 0đ và
      // Tổng phải trả 0đ, kể cả khi ô giảm trừ còn giữ giá trị cũ; giảm trừ
      // thật (vd 14.028đ trên HĐ 616) vẫn hiện đủ khi đã có dòng.
      const adjustment = Math.min(Math.max(0, Number(adjRaw) || 0), beforeTax + vat);
      setTotals({ beforeTax, vat, adjustment, total: beforeTax + vat - adjustment, rate });
    };
    compute();
    form.addEventListener("input", compute);
    form.addEventListener("change", compute);
    return () => {
      form.removeEventListener("input", compute);
      form.removeEventListener("change", compute);
    };
  }, []);

  const fmt = (n: number) => n.toLocaleString("vi-VN");
  return (
    <div data-service-vat-summary className="rounded-md border border-sand-border bg-sand px-3 py-2 text-sm text-sand-ink">
      <p className="font-medium">Tóm tắt hoá đơn mua dịch vụ</p>
      <p>
        Trước thuế: <strong>{fmt(totals.beforeTax)}đ</strong>
        {" · "}VAT {totals.rate}%: <strong>{fmt(totals.vat)}đ</strong>
        {totals.adjustment > 0 && (
          <>{" · "}Giảm trừ: <strong>−{fmt(totals.adjustment)}đ</strong></>
        )}
        {" · "}Tổng phải trả: <strong>{fmt(totals.total)}đ</strong>
      </p>
      <p className="text-xs text-sand-muted">
        Khoản phải trả khi xác nhận = tổng đã gồm VAT và đã trừ giảm trừ. Không nhập kho, không tạo lô.
      </p>
    </div>
  );
}
