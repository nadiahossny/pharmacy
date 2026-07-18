'use client';

import React, { useState } from 'react';

export default function ReviewForm() {
  const [isOpen, setIsOpen] = useState(false);

  if (!isOpen) {
    return (
      <div className="mt-8 text-center">
        <button 
          onClick={() => setIsOpen(true)}
          className="bg-primary text-white font-bold py-3 px-8 rounded-xl shadow-sm hover:shadow-md hover:-translate-y-1 transition-all"
        >
          أضف تقييمك
        </button>
      </div>
    );
  }

  return (
    <div className="mt-10 max-w-2xl mx-auto bg-muted/20 p-6 md:p-8 rounded-2xl border border-border text-right">
      <h3 className="text-xl font-bold text-foreground mb-6">شاركنا رأيك وتجربتك</h3>
      <form onSubmit={(e) => { e.preventDefault(); alert('شكراً لك! سيتم مراجعة تقييمك ونشره قريباً.'); setIsOpen(false); }} className="space-y-4">
        <div>
          <label className="block text-sm font-bold text-foreground mb-2">الاسم</label>
          <input required type="text" className="w-full bg-white border border-border rounded-xl px-4 py-3 focus:outline-none focus:ring-2 focus:ring-primary/20 focus:border-primary transition-colors text-foreground placeholder:text-muted-foreground" placeholder="اسمك الكريم..." />
        </div>
        <div>
          <label className="block text-sm font-bold text-foreground mb-2">التقييم</label>
          <div className="flex flex-row-reverse justify-end gap-2 text-muted-foreground">
            {[5,4,3,2,1].map((star) => (
              <label key={star} className="cursor-pointer hover:text-yellow-400 transition-colors">
                <input type="radio" name="rating" value={star} className="sr-only" required />
                <svg className="w-8 h-8 fill-current" viewBox="0 0 20 20"><path d="M9.049 2.927c.3-.921 1.603-.921 1.902 0l1.07 3.292a1 1 0 00.95.69h3.462c.969 0 1.371 1.24.588 1.81l-2.8 2.034a1 1 0 00-.364 1.118l1.07 3.292c.3.921-.755 1.688-1.54 1.118l-2.8-2.034a1 1 0 00-1.175 0l-2.8 2.034c-.784.57-1.838-.197-1.539-1.118l1.07-3.292a1 1 0 00-.364-1.118L2.98 8.72c-.783-.57-.38-1.81.588-1.81h3.461a1 1 0 00.951-.69l1.07-3.292z"/></svg>
              </label>
            ))}
          </div>
        </div>
        <div>
          <label className="block text-sm font-bold text-foreground mb-2">تعليقك</label>
          <textarea required rows={4} className="w-full bg-white border border-border rounded-xl px-4 py-3 focus:outline-none focus:ring-2 focus:ring-primary/20 focus:border-primary transition-colors text-foreground placeholder:text-muted-foreground resize-none" placeholder="اكتب تجربتك معنا هنا..."></textarea>
        </div>
        <div className="flex items-center justify-end gap-3 pt-2">
          <button type="button" onClick={() => setIsOpen(false)} className="text-muted-foreground font-bold hover:text-foreground px-4 py-2 transition-colors">
            إلغاء
          </button>
          <button type="submit" className="bg-primary text-white font-bold py-2.5 px-6 rounded-xl hover:shadow-md transition-all">
            نشر التقييم
          </button>
        </div>
      </form>
    </div>
  );
}
