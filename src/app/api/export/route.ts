import { NextRequest, NextResponse } from "next/server";
import { createClient } from "@/lib/supabase/server";
import { fetchAllPages } from "@/lib/pagination";
import { getBusinessLineContext } from "@/lib/business-lines";

const exportViews = new Map([
  ["v_supplier_consignment", { keys: ["supplier_id"], lineView: "v_supplier_consignment_by_line" }],
  ["v_partner_consignment", { keys: ["partner_id"], lineView: "v_partner_consignment_by_line" }],
  ["v_product_stock", { keys: ["product_id"], lineView: "v_product_stock" }],
  ["v_batch_stock", { keys: ["batch_id", "location_id"], lineView: "v_batch_stock" }],
  ["v_consumption_progress", { keys: ["report_id", "product_id", "qty_consumed"] }],
]);

function toCsv(rows: Record<string, unknown>[]): string {
  if (!rows.length) return "";
  const headers = Object.keys(rows[0]);
  const esc = (v: unknown) => {
    const s = v === null || v === undefined ? "" : String(v);
    return /[",\n]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s;
  };
  return [
    headers.join(","),
    ...rows.map((r) => headers.map((h) => esc(r[h])).join(",")),
  ].join("\n");
}

export async function GET(request: NextRequest) {
  const view = request.nextUrl.searchParams.get("view") ?? "";
  const spec = exportViews.get(view);
  if (!spec) {
    return NextResponse.json({ error: "Không được phép xem báo cáo này" }, { status: 400 });
  }
  const supabase = await createClient();
  if (!supabase) {
    return NextResponse.json({ error: "Hệ thống chưa cài đặt xong — hãy báo chủ cửa hàng." }, { status: 503 });
  }
  const ctx = await getBusinessLineContext();
  if (ctx.mode === "NONE") {
    return NextResponse.json({ error: "Tài khoản chưa được gán ngành hàng." }, { status: 403 });
  }
  const lineParam = (request.nextUrl.searchParams.get("line") ?? ctx.code ?? "ALL").toUpperCase();
  if (lineParam === "ALL" && !ctx.canSeeAll) {
    return NextResponse.json({ error: "Bạn chỉ được xuất dữ liệu của ngành được giao." }, { status: 403 });
  }
  let lineId: string | null = null;
  if (lineParam !== "ALL") {
    const { data: line, error } = await supabase
      .from("business_lines")
      .select("id, code")
      .eq("code", lineParam)
      .eq("is_active", true)
      .maybeSingle();
    if (error) return NextResponse.json({ error: "Không tải được ngành hàng." }, { status: 500 });
    if (!line) {
      return NextResponse.json({ error: `Ngành hàng "${lineParam}" không tồn tại hoặc đang tắt.` }, { status: 400 });
    }
    if (!ctx.canSeeAll && !ctx.lines.some((allowed) => allowed.id === line.id)) {
      return NextResponse.json({ error: "Không được xuất dữ liệu ngành khác." }, { status: 403 });
    }
    lineId = line.id as string;
  }
  if (lineId && !spec.lineView) {
    return NextResponse.json({ error: "Báo cáo này chỉ có ở chế độ Toàn công ty." }, { status: 400 });
  }
  const selectedView = lineId && spec.lineView ? spec.lineView : view;
  let csv: string;
  try {
    const rows = await fetchAllPages((from, to) => {
      let query = supabase.from(selectedView).select("*");
      if (lineId) query = query.eq("business_line_id", lineId);
      for (const key of spec.keys) query = query.order(key);
      return query.range(from, to);
    });
    csv = toCsv(rows);
  } catch {
    return NextResponse.json({ error: "Không tải được dữ liệu để xuất CSV." }, { status: 500 });
  }
  const fileName = lineId ? `${view}-${lineParam.toLowerCase()}.csv` : `${view}.csv`;
  return new NextResponse("﻿" + csv, {
    headers: {
      "Content-Type": "text/csv; charset=utf-8",
      "Content-Disposition": `attachment; filename="${fileName}"`,
    },
  });
}
