import Link from "next/link";
import type { ReactNode } from "react";
import { STATUS_LABELS } from "@/lib/types";

export const inputCls =
  "w-full min-h-[44px] rounded-lg border border-sand-border px-3 py-2 text-base focus:border-sand-brand focus:outline-none focus:ring-1 focus:ring-sand-brand bg-sand-card sm:text-sm";
export const labelCls = "block text-xs font-medium text-sand-muted mb-1";
export const btnCls =
  "inline-flex min-h-[44px] items-center justify-center rounded-lg bg-sand-brand px-4 py-2 text-sm font-medium text-white shadow-sm hover:bg-sand-brandHover focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-sand-brand disabled:opacity-50 transition-colors";
export const btnGhostCls =
  "inline-flex min-h-[44px] items-center justify-center rounded-lg border border-sand-border bg-sand-card px-3.5 py-2 text-xs font-medium text-sand-ink hover:bg-sand focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-sand-muted transition-colors";
export const thCls =
  "sticky top-0 z-10 bg-sand/95 backdrop-blur-sm px-3.5 py-2.5 text-left text-xs font-semibold uppercase tracking-wider text-sand-muted border-b border-sand-border";
export const tdCls = "px-3.5 py-2.5 text-sm text-sand-ink";

export function PageHeader({
  title,
  description,
  action,
}: {
  title: string;
  description?: string;
  action?: ReactNode;
}) {
  return (
    <div className="mb-6 flex flex-wrap items-start justify-between gap-3">
      <div>
        <h1 className="text-2xl font-bold text-sand-ink">{title}</h1>
        {description && <p className="mt-1 text-sm text-sand-muted">{description}</p>}
      </div>
      {action}
    </div>
  );
}

export type CardTone = "blue" | "sky" | "amber" | "emerald" | "violet" | "rose" | "slate";

// Minimal Enterprise: thẻ kem, viền nhạt, chỉ một vạch màu trên cùng
// theo ngữ nghĩa (xanh dương thao tác chính, lục doanh thu, hổ phách cảnh
// báo, đỏ nguy hiểm, tím công nợ).
const CARD_TONE_TOP: Record<CardTone, string> = {
  blue: "border-t-blue-600",
  sky: "border-t-sky-500",
  amber: "border-t-amber-500",
  emerald: "border-t-emerald-500",
  violet: "border-t-violet-500",
  rose: "border-t-rose-500",
  slate: "border-t-slate-400",
};

export function Card({
  title,
  children,
  className = "",
  tone,
}: {
  title?: string;
  children: ReactNode;
  className?: string;
  tone?: CardTone;
}) {
  return (
    <div
      className={
        tone
          ? `rounded-lg border border-sand-border border-t-4 bg-sand-card shadow-sm ${CARD_TONE_TOP[tone]} ${className}`
          : `rounded-lg border border-sand-border bg-sand-card shadow-sm ${className}`
      }
    >
      {title && (
        <div className="border-b border-sand-soft px-4 py-3 text-sm font-semibold text-sand-ink">
          {title}
        </div>
      )}
      <div className="p-4">{children}</div>
    </div>
  );
}

export function NotConfigured() {
  return (
    <div className="rounded-lg border border-amber-300 bg-amber-50 p-4 text-sm text-amber-800">
      <p className="font-semibold">Hệ thống chưa cài đặt xong.</p>
      <p className="mt-1">
        Hãy tạo một project Supabase, chạy các file SQL trong{" "}
        <code className="rounded bg-amber-100 px-1">supabase/migrations/</code> (theo
        thứ tự 0001 → 0002 → 0003), rồi đặt{" "}
        <code className="rounded bg-amber-100 px-1">NEXT_PUBLIC_SUPABASE_URL</code>{" "}
        và{" "}
        <code className="rounded bg-amber-100 px-1">NEXT_PUBLIC_SUPABASE_ANON_KEY</code>{" "}
        trong <code className="rounded bg-amber-100 px-1">.env.local</code> và khởi động
        lại app. Xem <code className="rounded bg-amber-100 px-1">supabase/README.md</code>.
      </p>
    </div>
  );
}

export function EmptyState({ message }: { message: string }) {
  return <p className="py-6 text-center text-sm text-sand-muted">{message}</p>;
}

export function StatusBadge({ status }: { status: string }) {
  const colors: Record<string, string> = {
    DRAFT: "bg-sand text-sand-muted ring-1 ring-inset ring-slate-500/20",
    CONFIRMED: "bg-emerald-50 text-emerald-700 ring-1 ring-inset ring-emerald-600/20",
    CANCELLED: "bg-rose-50 text-rose-700 ring-1 ring-inset ring-rose-600/20",
    ISSUED: "bg-emerald-50 text-emerald-700 ring-1 ring-inset ring-emerald-600/20",
    UNPAID: "bg-rose-50 text-rose-700 ring-1 ring-inset ring-rose-600/20",
    PARTIAL: "bg-amber-50 text-amber-700 ring-1 ring-inset ring-amber-600/20",
    PAID: "bg-emerald-50 text-emerald-700 ring-1 ring-inset ring-emerald-600/20",
    ACTIVE: "bg-emerald-50 text-emerald-700 ring-1 ring-inset ring-emerald-600/20",
    DEPLETED: "bg-sand text-sand-muted ring-1 ring-inset ring-slate-400/20",
    NOT_INVOICED: "bg-amber-50 text-amber-700 ring-1 ring-inset ring-amber-600/20",
    INVOICED: "bg-emerald-50 text-emerald-700 ring-1 ring-inset ring-emerald-600/20",
  };
  return (
    <span
      className={`inline-flex items-center rounded-md px-2.5 py-1 text-xs font-medium ${colors[status] ?? "bg-sand text-sand-muted ring-1 ring-inset ring-slate-500/20"}`}
    >
      {STATUS_LABELS[status] ?? status}
    </span>
  );
}

export function TableWrap({ children }: { children: ReactNode }) {
  return (
    <div className="overflow-x-auto overflow-y-auto max-h-[75vh] rounded-lg border border-sand-border bg-sand-card shadow-sm">
      <table className="w-full border-collapse text-left">{children}</table>
    </div>
  );
}

export function BackLink({ href, label }: { href: string; label: string }) {
  return (
    <Link href={href} className="text-sm text-blue-600 hover:underline">
      ← {label}
    </Link>
  );
}
