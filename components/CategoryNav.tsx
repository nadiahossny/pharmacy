'use client';

import Link from 'next/link';
import { Pill, Baby, Smile, Zap, Droplet, Heart, Activity } from 'lucide-react';

const categories = [
  { id: 1, name: 'أدوية روشتة', icon: <Pill size={28} />, href: '#medicines' },
  { id: 2, name: 'تركيبات طبية', icon: <Droplet size={28} />, isTarkeebat: true, href: '#tarkeebat' },
  { id: 3, name: 'عناية الطفل', icon: <Baby size={28} />, href: '#bestsellers' },
  { id: 4, name: 'فيتامينات', icon: <Zap size={28} />, href: '#bestsellers' },
  { id: 5, name: 'العناية بالبشرة', icon: <Smile size={28} />, href: '#bestsellers' },
  { id: 6, name: 'عناية شخصية', icon: <Heart size={28} />, href: '#bestsellers' },
  { id: 7, name: 'مستلزمات طبية', icon: <Activity size={28} />, href: '#supplies' },
];

export default function CategoryNav() {
  return (
    <div className="bg-transparent py-4" id="categories">
      <div className="container mx-auto px-4">
        <div className="mb-4 flex items-end justify-between gap-4">
          <div>
            <p className="text-sm font-black text-primary">تسوق حسب الاحتياج</p>
            <h2 className="mt-1 text-2xl font-black text-slate-950">الأقسام الرئيسية</h2>
          </div>
          <Link href="#bestsellers" className="hidden rounded-lg border border-border px-3 py-2 text-sm font-bold text-slate-700 transition-colors hover:border-primary hover:text-primary sm:inline-flex">
            الأكثر طلباً
          </Link>
        </div>
        <div className="-mx-4 flex snap-x gap-3 overflow-x-auto px-4 pb-3 md:mx-0 md:grid md:grid-cols-7 md:overflow-visible md:px-0">
          {categories.map((cat) => (
            <Link key={cat.id} href={cat.href} className="group flex min-w-[126px] snap-start flex-col gap-3 rounded-lg border border-border bg-white p-4 transition-all hover:-translate-y-0.5 hover:border-primary/40 hover:shadow-md md:min-w-0">
              <div className="flex h-11 w-11 items-center justify-center rounded-lg bg-teal-50 text-primary transition-colors group-hover:bg-primary group-hover:text-white">
                {cat.icon}
              </div>
              <span className="text-sm font-black text-slate-800 transition-colors group-hover:text-primary">
                {cat.name}
              </span>
            </Link>
          ))}
        </div>
      </div>
    </div>
  );
}

