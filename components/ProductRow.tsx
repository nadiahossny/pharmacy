'use client';

import React, { useEffect, useState } from 'react';
import { ShoppingCart } from 'lucide-react';
import { useCartStore } from '@/lib/store/useCartStore';
import { toast } from 'sonner';

interface Medicine {
  id: string;
  name: string;
  category: string;
  description?: string;
  price: number | string;
  isAvailable: boolean;
  image?: string;
  imageUrl?: string;
}

interface ProductRowProps {
  title: string;
  filterCategory?: string;
}

export default function ProductRow({ title, filterCategory }: ProductRowProps) {
  const [medicines, setMedicines] = useState<Medicine[]>([]);
  const [mounted, setMounted] = useState(false);
  const addToCart = useCartStore((state) => state.addToCart);

  useEffect(() => {
    setMounted(true);
    const fetchMedicines = async () => {
      try {
        const url = filterCategory ? `/api/products?category=${encodeURIComponent(filterCategory)}` : '/api/products';
        const res = await fetch(url);
        if (res.ok) {
          const data = await res.json();
          setMedicines(data);
        }
      } catch (error) {
        console.error('Failed to fetch products', error);
      }
    };
    fetchMedicines();
  }, [filterCategory]);

  if (!mounted) return null;
  if (medicines.length === 0) return null;

  const handleAddToCart = (med: Medicine) => {
    const price = typeof med.price === 'number' ? med.price : parseFloat(med.price);
    addToCart({
      id: med.id,
      name: med.name,
      price,
    });
    toast.success(`تم إضافة ${med.name} للسلة`);
  };

  return (
    <div className="bg-transparent py-6">
      <div className="container mx-auto px-4">
        <div className="mb-5 flex items-end justify-between gap-4">
          <h2 className="text-2xl font-black text-slate-950">{title}</h2>
          <button className="rounded-lg px-3 py-2 text-sm font-bold text-primary transition-colors hover:bg-primary/10">عرض الكل</button>
        </div>
        
        <div className="-mx-4 flex snap-x gap-4 overflow-x-auto px-4 pb-3 md:mx-0 md:grid md:grid-cols-3 md:overflow-visible md:px-0 lg:grid-cols-4 xl:grid-cols-5">
          {medicines.map((med) => {
            const isTarkeebat = med.category === 'تركيبات طبية' || med.category === 'تركيبات' || med.category === 'Tarkiba';
            const price = typeof med.price === 'number' ? med.price : parseFloat(med.price);
            const imageSrc = med.imageUrl || med.image;
            return (
              <div key={med.id} className="group relative flex min-w-[178px] max-w-[178px] snap-start flex-col rounded-lg border border-border bg-white p-3 shadow-sm transition-all hover:-translate-y-0.5 hover:border-primary/40 hover:shadow-lg md:min-w-0 md:max-w-none">
              {isTarkeebat && (
                <div className="absolute right-5 top-5 z-20">
                  <span className="rounded-full bg-white px-3 py-1 text-[10px] font-black text-primary shadow-sm ring-1 ring-teal-100">
                    تركيبة خاصة
                  </span>
                </div>
              )}

              <div className="relative mb-4 flex h-36 w-full items-center justify-center overflow-hidden rounded-lg bg-slate-50">
                {imageSrc ? (
                  <img src={imageSrc} alt={med.name} className="h-full w-full object-cover transition-transform duration-500 group-hover:scale-105" />
                ) : (
                  <span className="text-xs font-bold text-slate-300">لا توجد صورة</span>
                )}
                {!med.isAvailable && (
                  <div className="absolute inset-0 z-10 flex items-center justify-center bg-white/75 backdrop-blur-sm">
                    <span className="rounded-full bg-slate-100 px-3 py-1.5 text-xs font-black text-slate-500">غير متوفر</span>
                  </div>
                )}
              </div>
              
              <div className="flex flex-1 flex-col">
                <span className="mb-1.5 text-[11px] font-black uppercase text-muted-foreground">{med.category}</span>
                <h3 className="mb-2 line-clamp-2 min-h-10 text-sm font-black leading-snug text-slate-950">{med.name}</h3>
                {med.description && <p className="line-clamp-2 text-xs font-semibold leading-5 text-muted-foreground">{med.description}</p>}
                
                <div className="mt-auto flex items-center justify-between pt-4">
                  <span className="text-lg font-black text-slate-950">{price.toLocaleString('ar-EG')} <span className="text-xs font-bold text-muted-foreground">ج.م</span></span>
                  <button
                    onClick={() => handleAddToCart(med)}
                    disabled={!med.isAvailable}
                    className={`flex h-10 w-10 items-center justify-center rounded-lg transition-all ${!med.isAvailable ? 'cursor-not-allowed bg-slate-100 text-slate-400' : 'bg-primary text-white shadow-sm shadow-primary/20 hover:bg-teal-800 active:scale-95'}`}
                    aria-label={`إضافة ${med.name} للسلة`}
                  >
                    <ShoppingCart size={16} />
                  </button>
                </div>
              </div>
            </div>
            );
          })}
        </div>
      </div>
    </div>
  );
}

