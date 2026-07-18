'use client';

import React, { useRef, useState } from 'react';
import { Camera, UploadCloud, MapPin, CheckCircle } from 'lucide-react';
import { toast } from 'sonner';

export default function TarkeebatForm() {
  const [file, setFile] = useState<File | null>(null);
  const [deliveryMethod, setDeliveryMethod] = useState<'delivery' | 'pickup'>('delivery');
  const fileInputRef = useRef<HTMLInputElement>(null);

  const handleFileChange = (e: React.ChangeEvent<HTMLInputElement>) => {
    if (e.target.files && e.target.files[0]) {
      setFile(e.target.files[0]);
      toast.success('تم إرفاق الروشتة بنجاح');
    }
  };

  const handleDragOver = (e: React.DragEvent) => {
    e.preventDefault();
  };

  const handleDrop = (e: React.DragEvent) => {
    e.preventDefault();
    if (e.dataTransfer.files && e.dataTransfer.files[0]) {
      setFile(e.dataTransfer.files[0]);
      toast.success('تم إرفاق الروشتة بنجاح');
    }
  };

  return (
    <div className="bg-white rounded-2xl shadow-sm border border-border p-6 overflow-hidden">
      <div className="grid md:grid-cols-2 gap-8">
        
        {/* Left Side: Info */}
        <div className="bg-muted p-8 rounded-xl flex flex-col justify-center">
          <h2 className="text-2xl font-bold text-foreground mb-4">تركيبات مخصصة لك</h2>
          <p className="text-muted-foreground mb-6 leading-relaxed">
            نحن في صيدليات HMA نوفر لك أفضل خدمة لتركيب الأدوية والمستحضرات بدقة متناهية تحت إشراف نخبة من الصيادلة لضمان الجودة والفعالية.
          </p>
          <ul className="space-y-3">
            <li className="flex items-center gap-2 text-foreground font-medium"><CheckCircle size={20} className="text-primary" /> جودة مضمونة ومعتمدة</li>
            <li className="flex items-center gap-2 text-foreground font-medium"><CheckCircle size={20} className="text-primary" /> سرعة في التحضير والتوصيل</li>
            <li className="flex items-center gap-2 text-foreground font-medium"><CheckCircle size={20} className="text-primary" /> أسعار تنافسية</li>
          </ul>
        </div>

        {/* Right Side / Bottom Mobile: Form */}
        <div className="flex flex-col gap-6">
          <h3 className="text-xl font-bold text-foreground">أدخل تفاصيل التركيبة</h3>
          
          {/* Upload Zone */}
          <div 
            className="hidden md:flex flex-col items-center justify-center border-2 border-dashed border-primary/30 bg-muted/30 rounded-xl p-8 hover:bg-muted/50 transition-colors cursor-pointer min-h-[200px]"
            onClick={() => fileInputRef.current?.click()}
            onDragOver={handleDragOver}
            onDrop={handleDrop}
          >
            <UploadCloud size={48} className="text-primary mb-4" />
            <span className="font-bold text-foreground">اسحب الروشتة هنا أو اضغط للرفع</span>
            <span className="text-sm text-muted-foreground mt-2">صيغ مدعومة: JPG, PNG, PDF</span>
          </div>

          {/* Mobile Camera Button */}
          <div className="md:hidden">
            <button 
              onClick={() => fileInputRef.current?.click()}
              className="w-full flex items-center justify-center gap-2 bg-primary text-white py-4 rounded-xl active:scale-95 transition-transform min-h-[44px]"
            >
              <Camera size={24} />
              <span className="font-bold">التقط صورة للروشتة</span>
            </button>
          </div>

          <input 
            type="file" 
            className="hidden" 
            ref={fileInputRef} 
            onChange={handleFileChange} 
            accept="image/*" 
            capture="environment" 
          />

          {file && (
            <div className="bg-green-50 text-green-800 p-3 rounded-lg text-sm flex items-center gap-2 font-medium">
              <CheckCircle size={16} /> تم إرفاق الملف: {file.name}
            </div>
          )}

          <div className="space-y-4">
            <div>
              <label className="block text-sm font-bold text-foreground mb-1">اسم المريض</label>
              <input type="text" className="w-full bg-input/50 border border-border rounded-lg px-4 min-h-[44px] focus:ring-2 focus:ring-primary focus:outline-none" placeholder="أدخل اسم المريض" />
            </div>
            <div>
              <label className="block text-sm font-bold text-foreground mb-1">تعليمات إضافية (اختياري)</label>
              <textarea className="w-full bg-input/50 border border-border rounded-lg px-4 py-2 min-h-[80px] focus:ring-2 focus:ring-primary focus:outline-none" placeholder="أي تفاصيل إضافية للتحضير..."></textarea>
            </div>
          </div>

          {/* Delivery or Pickup Toggle */}
          <div className="bg-muted p-2 rounded-xl flex gap-2">
            <button 
              onClick={() => setDeliveryMethod('delivery')}
              className={`flex-1 min-h-[44px] flex items-center justify-center gap-2 font-bold rounded-lg transition-colors ${deliveryMethod === 'delivery' ? 'bg-white shadow-sm text-primary' : 'text-muted-foreground'}`}
            >
              <MapPin size={18} /> توصيل للمنزل
            </button>
            <button 
              onClick={() => setDeliveryMethod('pickup')}
              className={`flex-1 min-h-[44px] flex items-center justify-center gap-2 font-bold rounded-lg transition-colors ${deliveryMethod === 'pickup' ? 'bg-white shadow-sm text-primary' : 'text-muted-foreground'}`}
            >
              استلام من الفرع
            </button>
          </div>

          <button className="w-full bg-[#25D366] hover:bg-[#1B5E20] text-[#0F172A] min-h-[48px] rounded-xl font-bold flex items-center justify-center gap-2 active:scale-95 transition-all text-lg shadow-sm">
            <svg width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round"><path d="M22 16.92v3a2 2 0 0 1-2.18 2 19.79 19.79 0 0 1-8.63-3.07 19.5 19.5 0 0 1-6-6 19.79 19.79 0 0 1-3.07-8.67A2 2 0 0 1 4.11 2h3a2 2 0 0 1 2 1.72 12.84 12.84 0 0 0 .7 2.81 2 2 0 0 1-.45 2.11L8.09 9.91a16 16 0 0 0 6 6l1.27-1.27a2 2 0 0 1 2.11-.45 12.84 12.84 0 0 0 2.81.7A2 2 0 0 1 22 16.92z"/></svg>
            طلب التركيبة عبر واتساب
          </button>
        </div>

      </div>
    </div>
  );
}
