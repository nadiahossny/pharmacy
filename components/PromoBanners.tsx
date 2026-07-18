'use client';

import React from 'react';

export default function PromoBanners() {
  return (
    <div className="py-2 bg-transparent">
      <div className="container mx-auto px-4">
        {/* We can use a flex row with overflow for a horizontal slider */}
        <div className="flex md:grid md:grid-cols-2 overflow-x-auto hide-scrollbar gap-4 md:gap-6 pb-2 md:pb-4 -mx-4 md:mx-0 px-4 md:px-0 snap-x">
          
          <div className="min-w-[85%] md:min-w-0 h-40 md:h-48 rounded-[32px] bg-blue-50/50 p-6 md:p-8 flex flex-col justify-center relative overflow-hidden snap-center shrink-0 border border-blue-100/50 hover:shadow-[0_8px_30px_rgb(0,0,0,0.04)] transition-all duration-300 group">
            <div className="relative z-10 w-2/3">
              <span className="bg-white text-primary px-3 py-1.5 rounded-full text-[10px] font-bold tracking-wide mb-3 inline-block shadow-sm">عروض العيد</span>
              <h3 className="text-2xl font-bold mb-2 leading-tight text-slate-900 group-hover:text-primary transition-colors">خصم ٢٠٪ على العناية بالبشرة</h3>
              <p className="text-slate-500 text-sm font-medium">استخدم كود SKIN20</p>
            </div>
            {/* Decorative shape - Minimal */}
            <div className="absolute left-0 bottom-0 w-32 h-32 bg-primary/5 rounded-full -translate-x-1/2 translate-y-1/2 blur-2xl"></div>
          </div>

          <div className="min-w-[85%] md:min-w-0 h-40 md:h-48 rounded-[32px] bg-slate-50 p-6 md:p-8 flex flex-col justify-center relative overflow-hidden snap-center shrink-0 border border-slate-100 hover:shadow-[0_8px_30px_rgb(0,0,0,0.04)] transition-all duration-300 group">
            <div className="relative z-10 w-2/3">
              <span className="bg-white text-slate-600 px-3 py-1.5 rounded-full text-[10px] font-bold tracking-wide mb-3 inline-block shadow-sm">الأكثر مبيعاً</span>
              <h3 className="text-2xl font-bold mb-2 leading-tight text-slate-900 group-hover:text-primary transition-colors">فيتامينات ومكملات غذائية</h3>
              <p className="text-slate-500 text-sm font-medium">تشكيلة واسعة لتقوية المناعة</p>
            </div>
            <div className="absolute left-0 bottom-0 w-32 h-32 bg-slate-200/50 rounded-full -translate-x-1/2 translate-y-1/2 blur-2xl"></div>
          </div>

        </div>
      </div>
    </div>
  );
}

