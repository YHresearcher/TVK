"use client";

import { useState } from "react";
import ItemsRows from "@/components/ItemsRows";
import { inputCls, labelCls } from "@/components/ui";
import { RETURN_KINDS, RETURN_KIND_LABELS, RETURN_REASONS, RETURN_REASON_LABELS } from "@/lib/types";

type Option = { value: string; label: string };

export default function ReturnFields({ batches, sales, partners, suppliers }: {
  batches: Option[];
  sales: Option[];
  partners: Option[];
  suppliers: Option[];
}) {
  const [kind, setKind] = useState<string>("CUSTOMER_RETURN");
  const customer = kind === "CUSTOMER_RETURN";
  const supplier = kind === "SUPPLIER_RETURN";

  return (
    <>
      <div className="grid gap-3 md:grid-cols-2">
        <label className={labelCls}>
          Loại trả hàng
          <select name="return_kind" value={kind} onChange={(event) => setKind(event.target.value)} className={inputCls}>
            {RETURN_KINDS.map((value) => <option key={value} value={value}>{RETURN_KIND_LABELS[value]}</option>)}
          </select>
        </label>
        {supplier ? (
          <label className={labelCls}>
            Nhà cung cấp *
            <select name="supplier_id" required className={inputCls}>
              <option value="">— Chọn —</option>
              {suppliers.map((option) => <option key={option.value} value={option.value}>{option.label}</option>)}
            </select>
          </label>
        ) : (
          <label className={labelCls}>
            {customer ? "Đối tác (để trống nếu lấy theo phiếu bán)" : "Đối tác *"}
            <select name="partner_id" required={!customer} className={inputCls}>
              <option value="">— Chọn —</option>
              {partners.map((option) => <option key={option.value} value={option.value}>{option.label}</option>)}
            </select>
          </label>
        )}
      </div>
      <ItemsRows key={kind} fields={[
        customer
          ? { name: "sales_document_line_id", label: "Dòng bán gốc", type: "select", options: sales }
          : { name: "batch_id", label: "Lô gốc", type: "select", options: batches },
        { name: "qty", label: "Số lượng", type: "number" },
        { name: "reason", label: "Lý do", type: "select", options: RETURN_REASONS.map((value) => ({ value, label: RETURN_REASON_LABELS[value] })) },
      ]} initialRows={1} />
    </>
  );
}
