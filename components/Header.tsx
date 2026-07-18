'use client';

import React from 'react';
import { Search, MapPin, User, Menu, ShoppingBag, Phone } from 'lucide-react';
import Link from 'next/link';
import { toast } from 'sonner';

export default function Header() {
  return (
    <header className="sticky top-0 z-50 border-b border-border/80 bg-white/95 backdrop-blur-xl">
      <div className="bg-primary text-white">
        <div className="container mx-auto flex min-h-9 items-center justify-between px-4 text-xs font-bold">
          <a href="tel:+201113257977" className="flex items-center gap-2" dir="ltr">
            <Phone size={14} />
            +20 111 325 7977
          </a>
          <span className="hidden sm:inline">توصيل سريع في العصافرة وميامي</span>
          <button onClick={() => toast.info('سيتم تفعيل اختيار العنوان قريباً')} className="flex items-center gap-1">
            <MapPin size={14} />
            الإسكندرية
          </button>
        </div>
      </div>

      <div className="container mx-auto px-4 py-3">
        <div className="flex items-center justify-between gap-3">
          <div className="flex items-center gap-3 lg:gap-5">
            <button className="flex h-11 w-11 items-center justify-center rounded-lg text-slate-700 transition-colors hover:bg-muted lg:hidden" aria-label="القائمة">
              <Menu size={22} />
            </button>

            <Link href="/" className="flex min-h-11 items-center gap-3">
              <div className="flex h-10 w-10 items-center justify-center rounded-lg bg-primary text-white shadow-sm">
                <ShoppingBag size={21} />
              </div>
              <div className="leading-tight">
                <span className="block text-base font-black text-slate-950 sm:text-lg">صيدلية حسني محمد علي</span>
                <span className="hidden text-xs font-bold text-muted-foreground sm:block">HMA Pharmacies</span>
              </div>
            </Link>

            <nav className="hidden items-center gap-1 text-sm font-bold text-slate-700 lg:flex">
              <Link href="/#medicines" className="rounded-lg px-3 py-2 transition-colors hover:bg-muted hover:text-primary">الأدوية</Link>
              <Link href="/#tarkeebat" className="rounded-lg px-3 py-2 transition-colors hover:bg-muted hover:text-primary">التركيبات</Link>
              <Link href="/#supplies" className="rounded-lg px-3 py-2 transition-colors hover:bg-muted hover:text-primary">المستلزمات</Link>
              <Link href="/#reviews" className="rounded-lg px-3 py-2 transition-colors hover:bg-muted hover:text-primary">التقييمات</Link>
              <Link href="#contact" className="rounded-lg px-3 py-2 transition-colors hover:bg-muted hover:text-primary">الفروع</Link>
            </nav>
          </div>
          
          <div className="flex items-center gap-1 sm:gap-2">
            <Link href="/orders" className="flex h-10 w-10 items-center justify-center rounded-lg text-slate-600 transition-colors hover:bg-muted hover:text-primary" aria-label="طلباتي">
              <svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round"><path d="M6 2L3 6v14a2 2 0 0 0 2 2h14a2 2 0 0 0 2-2V6l-3-4z"/><line x1="3" y1="6" x2="21" y2="6"/><path d="M16 10a4 4 0 0 1-8 0"/></svg>
            </Link>

            <Link href="/profile" className="flex h-10 w-10 items-center justify-center rounded-lg text-slate-600 transition-colors hover:bg-muted hover:text-primary" aria-label="حسابي">
              <User size={20} />
            </Link>
          </div>
        </div>

        <div className="relative mt-3 lg:absolute lg:left-1/2 lg:top-[53px] lg:mt-0 lg:w-[440px] lg:-translate-x-1/2">
            <input 
              type="text" 
              placeholder="ابحث عن دواء أو منتج صحي"
              className="min-h-[44px] w-full rounded-lg border border-border bg-slate-50 py-2 pl-4 pr-11 text-sm text-slate-800 outline-none transition-all placeholder:text-slate-400 focus:border-primary focus:bg-white focus:ring-4 focus:ring-primary/10"
            />
            <Search className="absolute right-3.5 top-1/2 -translate-y-1/2 text-slate-400" size={19} />
        </div>
      </div>
    </header>
  );
}
