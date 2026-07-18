import type { Metadata } from "next";
import { Cairo } from "next/font/google";
import "./globals.css";
import { Toaster } from 'sonner';

const cairo = Cairo({ subsets: ["arabic"], display: 'swap' });

export const metadata: Metadata = {
  title: "صيدلية حسني محمد علي - للتركيبات العلاجية",
  description: "صيدلية حسني محمد علي — اطلب أدويتك وتركيباتك العلاجية لتصلك حتى باب المنزل.",
  keywords: ["صيدلية", "حسني محمد علي", "تركيبات علاجية", "دواء", "روشتة"],
};

export default function RootLayout({
  children,
}: Readonly<{
  children: React.ReactNode;
}>) {
  return (
    <html lang="ar" dir="rtl">
      <body className={`${cairo.className} min-h-screen bg-background text-foreground relative`}>
        {children}
        <Toaster position="top-center" richColors dir="rtl" />
      </body>
    </html>
  );
}
