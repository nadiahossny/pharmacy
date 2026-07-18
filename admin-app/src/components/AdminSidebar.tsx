"use client";

import React, { useEffect, useState } from 'react';
import Link from 'next/link';
import { usePathname, useRouter } from 'next/navigation';
import { LayoutDashboard, Pill, Stethoscope, MessageSquare, LogOut, ShoppingCart } from 'lucide-react';

export default function AdminSidebar() {
  const pathname = usePathname();
  const router = useRouter();
  const [mounted, setMounted] = useState(false);

  useEffect(() => {
    setMounted(true);
  }, []);

  const handleLogout = () => {
    localStorage.removeItem('pharmacy_admin_token');
    router.push('/login');
  };

  if (!mounted) return null;

  // Don't show sidebar on login page
  if (pathname === '/login') return null;

  const links = [
    { href: '/orders', label: 'إدارة الطلبات', icon: ShoppingCart },
    { href: '/medicines', label: 'إدارة الأدوية', icon: Pill },
    { href: '/services', label: 'إدارة الخدمات', icon: Stethoscope },
    { href: '/reviews', label: 'التقييمات', icon: MessageSquare },
  ];

  return (
    <aside className="w-64 bg-white border-l border-primary/10 min-h-screen p-4 flex flex-col fixed right-0 top-0 shadow-[0_0_40px_rgba(163,196,243,0.05)]">
      <div className="mb-8 p-4">
        <h2 className="text-xl font-bold text-primary-800">لوحة الإدارة</h2>
      </div>

      <nav className="flex-1 space-y-2">
        {links.map((link) => {
          const Icon = link.icon;
          const isActive = pathname === link.href || (pathname.startsWith(link.href) && link.href !== '/');
          return (
            <Link 
              key={link.href} 
              href={link.href}
              className={`flex items-center gap-3 px-4 py-3 rounded-xl transition-all ${
                isActive ? 'bg-primary text-primary-foreground font-bold shadow-md shadow-primary/20' : 'text-foreground/70 hover:bg-muted hover:text-foreground'
              }`}
            >
              <Icon className="w-5 h-5" />
              <span>{link.label}</span>
            </Link>
          );
        })}
      </nav>

      <button 
        onClick={handleLogout}
        className="flex items-center gap-3 px-4 py-3 text-muted-foreground hover:bg-muted/50 hover:text-foreground rounded-lg transition-colors mt-auto w-full text-right"
      >
        <LogOut className="w-5 h-5" />
        <span>تسجيل الخروج</span>
      </button>
    </aside>
  );
}
