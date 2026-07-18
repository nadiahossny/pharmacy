'use client';

import React from 'react';
import { Camera, ChevronLeft, MessageCircle, Truck } from 'lucide-react';

export default function PrescriptionUpload() {
  const whatsappNumber = "201113257977";

  return (
    <div className="bg-transparent py-2">
      <div className="container mx-auto px-4">
        <a 
          href={`https://wa.me/${whatsappNumber}?text=${encodeURIComponent("مرحباً، أريد صرف هذه الروشتة:")}`}
          target="_blank"
          rel="noreferrer"
          className="group grid w-full gap-4 rounded-lg border border-teal-100 bg-white p-4 shadow-sm transition-all hover:-translate-y-0.5 hover:border-primary/30 hover:shadow-lg md:grid-cols-[1fr_auto]"
        >
          <div className="flex items-center gap-4">
            <div className="flex h-12 w-12 shrink-0 items-center justify-center rounded-lg bg-primary text-white transition-transform group-hover:scale-105">
              <Camera size={24} />
            </div>
            <div>
              <h3 className="flex flex-wrap items-center gap-2 text-base font-black text-slate-950">
                صور روشتتك وابعتها
                <span className="rounded-full bg-accent px-2 py-0.5 text-[11px] font-black text-accent-foreground">الأسرع</span>
              </h3>
              <p className="mt-1 text-sm font-semibold text-muted-foreground">صيدلي يراجع الطلب، يجهزه، ثم يرسله لواتساب للتأكيد.</p>
            </div>
          </div>
          <div className="flex items-center justify-between gap-3 md:justify-end">
            <div className="hidden items-center gap-2 text-sm font-bold text-slate-600 sm:flex">
              <MessageCircle size={17} className="text-primary" />
              واتساب
            </div>
            <div className="hidden items-center gap-2 text-sm font-bold text-slate-600 sm:flex">
              <Truck size={17} className="text-primary" />
              توصيل
            </div>
            <div className="flex h-10 w-10 items-center justify-center rounded-lg bg-primary/10 text-primary transition-colors group-hover:bg-primary group-hover:text-white">
              <ChevronLeft size={20} />
            </div>
          </div>
        </a>
      </div>
    </div>
  );
}
