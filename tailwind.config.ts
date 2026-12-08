import type { Config } from "tailwindcss";

const config: Config = {
  content: [
    "./src/pages/**/*.{js,ts,jsx,tsx,mdx}",
    "./src/components/**/*.{js,ts,jsx,tsx,mdx}",
    "./src/app/**/*.{js,ts,jsx,tsx,mdx}",
  ],
  theme: {
    extend: {
      colors: {
        background: "var(--background)",
        foreground: "var(--foreground)",
        // Bộ màu Beige Nâu (chốt 08/12/2026): nền app beige, thẻ kem,
        // viền beige, chữ nâu đậm, chữ phụ nâu (đậm hơn #7D6C5B gốc
        // để đạt WCAG AA 4.5:1 trên cả 3 nền — xem ghi chú contrast),
        // nút chính nâu. Xanh #0369A1 (link/số nhấn) và màu trạng
        // thái (emerald/amber/rose) giữ nguyên, không đổi ở đây.
        sand: {
          DEFAULT: "#F1EAE0",
          card: "#FCF8F1",
          soft: "#EDE4D1",
          border: "#E3D6C2",
          ink: "#2C2118",
          muted: "#74634F",
          brand: "#8A5A33",
          brandHover: "#744A28",
        },
      },
    },
  },
  plugins: [],
};
export default config;
