"use client";

import "./globals.css";
import React, { useEffect, useState } from 'react';
import { useRouter, usePathname } from 'next/navigation';
import AdminSidebar from '@/components/AdminSidebar';

export default function AdminLayout({ children }: { children: React.ReactNode }) {
  const router = useRouter();
  const pathname = usePathname();
  const [isAuthenticated, setIsAuthenticated] = useState(false);
  const [mounted, setMounted] = useState(false);

  useEffect(() => {
    setMounted(true);
    const token = localStorage.getItem('pharmacy_admin_token');
    
    if (!token && pathname !== '/login') {
      router.push('/login');
    } else {
      setIsAuthenticated(true);
    }
  }, [pathname, router]);

  if (!mounted) return null;

  if (!isAuthenticated && pathname !== '/login') {
    return (
      <html lang="ar" dir="rtl">
        <body>
          <div className="min-h-screen flex items-center justify-center text-muted-foreground">جاري التحقق...</div>
        </body>
      </html>
    );
  }

  const isLogin = pathname === '/login';

  return (
    <html lang="ar" dir="rtl">
      <body>
        <div className="min-h-screen bg-background flex">
          {!isLogin && <AdminSidebar />}
          <main className={`flex-1 p-8 ${!isLogin ? 'mr-64' : ''}`}>
            {children}
          </main>
        </div>
      </body>
    </html>
  );
}
