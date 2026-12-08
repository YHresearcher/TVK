import { redirect } from "next/navigation";
import HelpButton from "@/components/HelpButton";
import MobileTopBar from "@/components/MobileTopBar";
import Sidebar from "@/components/Sidebar";
import { signOutAction } from "@/lib/actions";
import SubmitButton from "@/components/SubmitButton";
import { getBusinessLineContext, type BusinessLineContext } from "@/lib/business-lines";
import { getCurrentProfile } from "@/lib/queries";
import { isSupabaseConfigured } from "@/lib/supabase/server";
import { BUSINESS_LINE_LABELS, ROLE_LABELS } from "@/lib/types";

export const dynamic = "force-dynamic";

export default async function DashboardLayout({
  children,
}: {
  children: React.ReactNode;
}) {
  let userName = "Chế độ cài đặt";
  let role = "Chưa cấu hình Supabase";
  let rawRole = "";
  // P2: ngữ cảnh ngành hàng tải một lần ở layout, truyền xuống sidebar
  // (switcher) + mobile top bar (nhãn ngành) và các trang con dùng lại
  // qua getBusinessLineContext() khi cần.
  let lineCtx: BusinessLineContext = {
    mode: "NONE",
    code: null,
    lineId: null,
    lines: [],
    canSeeAll: false,
    role: null,
    userId: null,
  };

  if (isSupabaseConfigured()) {
    const { data: profile } = await getCurrentProfile();
    if (!profile) {
      // Signed in but no profile row: show a clear dead end instead of
      // redirecting to /login, which would bounce straight back here.
      return (
        <div className="flex min-h-screen items-center justify-center bg-sand-soft px-4">
          <div className="w-full max-w-md rounded-xl border border-sand-border bg-sand-card p-8 shadow-xl">
            <h1 className="text-xl font-bold text-sand-ink">Tài khoản chưa sẵn sàng</h1>
            <p className="mt-2 text-sm text-sand-muted">
              Bạn đã đăng nhập, nhưng chưa có hồ sơ TVK nào gắn với tài khoản
              này. Hãy nhờ chủ cửa hàng tạo hồ sơ cho bạn (Cài đặt → Người dùng
              &amp; vai trò), rồi đăng nhập lại.
            </p>
            <form action={signOutAction} className="mt-5">
              <SubmitButton
                className="w-full rounded-md bg-sand-brand px-4 py-2 text-sm font-medium text-white hover:bg-sand-brandHover"
              >
                Đăng xuất
              </SubmitButton>
            </form>
          </div>
        </div>
      );
    }
    if (profile.must_change_password) {
      // Đang dùng mật khẩu tạm hoặc vừa yêu cầu đặt lại: bắt buộc đổi
      // mật khẩu đạt chuẩn trước khi vào bất kỳ trang nào của hệ thống.
      redirect("/auth/change-password");
    }
    userName = profile.full_name;
    role = ROLE_LABELS[profile.role] ?? profile.role;
    rawRole = profile.role;
    lineCtx = await getBusinessLineContext();
  }

  const lineLabel =
    lineCtx.mode === "ALL"
      ? "Toàn doanh nghiệp"
      : lineCtx.mode === "LINE" && lineCtx.code
        ? BUSINESS_LINE_LABELS[lineCtx.code]
        : "Chưa gán ngành";

  return (
    <div className="flex min-h-screen">
      <Sidebar userName={userName} role={role} rawRole={rawRole} context={lineCtx} />
      <div className="flex min-w-0 flex-1 flex-col">
        {/* Thanh trên cùng cho màn hình nhỏ: hamburger + Trợ giúp.
            Từ lg trở lên ẩn — khi đó dùng sidebar tĩnh và hàng Trợ giúp
            bên dưới như cũ. */}
        <MobileTopBar role={rawRole} lineLabel={lineLabel} />
        <main className="min-w-0 flex-1 px-4 py-6 sm:px-6">
          <div className="mb-4 hidden items-center justify-end lg:flex">
            <HelpButton role={rawRole} />
          </div>
          {children}
        </main>
      </div>
    </div>
  );
}
