'use client';

import React, { useState, useEffect } from 'react';
import Header from '@/components/Header';
import Footer from '@/components/Footer';
import Cart from '@/components/Cart';
import { User, Phone, MapPin, Save, ArrowRight } from 'lucide-react';
import Link from 'next/link';
import { toast } from 'sonner';

export default function ProfilePage() {
  const [name, setName] = useState('');
  const [phone, setPhone] = useState('');
  const [address, setAddress] = useState('');

  useEffect(() => {
    // Load existing profile from localStorage if any
    const savedProfile = localStorage.getItem('pharmacy_customer_profile');
    if (savedProfile) {
      const parsed = JSON.parse(savedProfile);
      setName(parsed.name || '');
      setPhone(parsed.phone || '');
      setAddress(parsed.address || '');
    }
  }, []);

  const handleSave = (e: React.FormEvent) => {
    e.preventDefault();
    localStorage.setItem('pharmacy_customer_profile', JSON.stringify({ name, phone, address }));
    toast.success('تم حفظ البيانات بنجاح!');
  };

  return (
    <div className="min-h-screen flex flex-col bg-background">
      <Header />
      
      <main className="flex-grow container mx-auto px-4 py-8 md:py-16">
        <div className="max-w-2xl mx-auto">
          
          <div className="flex items-center gap-4 mb-8">
            <Link href="/" className="p-2 bg-muted rounded-full text-muted-foreground hover:text-foreground transition-colors">
              <ArrowRight size={20} />
            </Link>
            <h1 className="text-3xl font-extrabold text-foreground">إعدادات الحساب</h1>
          </div>

          <div className="bg-white rounded-3xl p-6 md:p-10 shadow-sm border border-primary/10">
            
            <div className="flex items-center gap-4 mb-8 pb-8 border-b border-muted">
              <div className="w-20 h-20 bg-primary/10 rounded-full flex items-center justify-center text-primary">
                <User size={40} />
              </div>
              <div>
                <h2 className="text-2xl font-bold text-foreground">{name || 'مستخدم جديد'}</h2>
                <p className="text-muted-foreground">تحديث بياناتك لتسهيل عملية الطلب</p>
              </div>
            </div>

            <form onSubmit={handleSave} className="space-y-6">
              <div>
                <label className="block text-sm font-bold text-foreground mb-2 flex items-center gap-2">
                  <User size={16} className="text-primary" />
                  الاسم الكامل
                </label>
                <input 
                  type="text" 
                  value={name}
                  onChange={(e) => setName(e.target.value)}
                  className="w-full px-4 py-3 bg-muted/50 border border-input rounded-xl focus:ring-2 focus:ring-primary focus:outline-none transition-all"
                  placeholder="أدخل اسمك الكريم"
                />
              </div>

              <div>
                <label className="block text-sm font-bold text-foreground mb-2 flex items-center gap-2">
                  <Phone size={16} className="text-primary" />
                  رقم الهاتف (واتساب)
                </label>
                <input 
                  type="tel" 
                  value={phone}
                  onChange={(e) => setPhone(e.target.value)}
                  className="w-full px-4 py-3 bg-muted/50 border border-input rounded-xl focus:ring-2 focus:ring-primary focus:outline-none transition-all"
                  dir="ltr"
                  placeholder="+201xxxxxxxxx"
                />
              </div>

              <div>
                <label className="block text-sm font-bold text-foreground mb-2 flex items-center gap-2">
                  <MapPin size={16} className="text-primary" />
                  العنوان التفصيلي
                </label>
                <textarea 
                  value={address}
                  onChange={(e) => setAddress(e.target.value)}
                  className="w-full px-4 py-3 bg-muted/50 border border-input rounded-xl focus:ring-2 focus:ring-primary focus:outline-none h-32 resize-none transition-all"
                  placeholder="الشارع، رقم العمارة، رقم الشقة، علامة مميزة..."
                />
              </div>

              <button 
                type="submit"
                className="w-full flex items-center justify-center gap-2 bg-primary text-white font-bold py-4 rounded-xl hover:bg-teal-800 transition-colors shadow-lg shadow-primary/20 mt-8"
              >
                <Save size={20} />
                حفظ التغييرات
              </button>
            </form>
          </div>

        </div>
      </main>

      <Footer />
      <Cart />
    </div>
  );
}
