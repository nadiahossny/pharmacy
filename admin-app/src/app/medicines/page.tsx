"use client";

import React, { useState, useEffect } from 'react';
import { Plus, Edit2, Trash2 } from 'lucide-react';
import { toast } from 'sonner';

interface Medicine {
  id: string;
  name: string;
  category: string;
  description: string;
  price: string;
  isAvailable: boolean;
  imageUrl?: string;
}

export default function MedicinesAdmin() {
  const [medicines, setMedicines] = useState<Medicine[]>([]);
  const [isModalOpen, setIsModalOpen] = useState(false);
  const [editingMed, setEditingMed] = useState<Medicine | null>(null);

  // Form State
  const [name, setName] = useState('');
  const [category, setCategory] = useState('');
  const [description, setDescription] = useState('');
  const [price, setPrice] = useState('');
  const [imageUrl, setImageUrl] = useState('');
  const [isAvailable, setIsAvailable] = useState(true);

  const fetchMedicines = async () => {
    try {
      const res = await fetch('/api/products');
      if (res.ok) {
        const data = await res.json();
        setMedicines(data);
      }
    } catch (error) {
      console.error('Failed to fetch medicines', error);
      toast.error('فشل في تحميل الأدوية');
    }
  };

  useEffect(() => {
    fetchMedicines();
  }, []);

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    try {
      if (editingMed) {
        const res = await fetch(`/api/products/${editingMed.id}`, {
          method: 'PATCH',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ name, category, description, price: parseFloat(price), imageUrl, isAvailable }),
        });
        if (res.ok) {
          toast.success('تم التعديل بنجاح');
          fetchMedicines();
        }
      } else {
        const res = await fetch('/api/products', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ name, category, description, price: parseFloat(price), imageUrl, isAvailable }),
        });
        if (res.ok) {
          toast.success('تمت الإضافة بنجاح');
          fetchMedicines();
        }
      }
      closeModal();
    } catch (error) {
      console.error(error);
      toast.error('حدث خطأ');
    }
  };

  const handleDelete = async (id: string) => {
    if(confirm('هل أنت متأكد من حذف هذا الدواء؟')) {
      try {
        const res = await fetch(`/api/products/${id}`, { method: 'DELETE' });
        if (res.ok) {
          toast.success('تم الحذف بنجاح');
          fetchMedicines();
        }
      } catch (error) {
        console.error(error);
        toast.error('حدث خطأ أثناء الحذف');
      }
    }
  };

  const openModal = (med?: Medicine) => {
    if (med) {
      setEditingMed(med);
      setName(med.name);
      setCategory(med.category);
      setDescription(med.description);
      setPrice(med.price);
      setImageUrl(med.imageUrl || '');
      setIsAvailable(med.isAvailable);
    } else {
      setEditingMed(null);
      setName('');
      setCategory('');
      setDescription('');
      setPrice('');
      setImageUrl('');
      setIsAvailable(true);
    }
    setIsModalOpen(true);
  };

  const closeModal = () => {
    setIsModalOpen(false);
  };

  return (
    <div>
      <div className="flex justify-between items-center mb-8">
        <div>
          <h1 className="text-2xl font-bold text-foreground">إدارة الأدوية</h1>
          <p className="text-muted-foreground text-sm mt-1">أضف، عدل، أو احذف الأدوية المعروضة في الموقع</p>
        </div>
        <button 
          onClick={() => openModal()}
          className="bg-primary text-white px-4 py-2 rounded-lg flex items-center gap-2 hover:bg-primary/90 transition-colors"
        >
          <Plus className="w-5 h-5" />
          <span>إضافة دواء</span>
        </button>
      </div>

      <div className="bg-white rounded-3xl shadow-[0_4px_20px_rgba(163,196,243,0.1)] border border-primary/10 overflow-hidden">
        <table className="w-full text-right">
          <thead className="bg-muted/40 border-b border-primary/10">
            <tr>
              <th className="px-6 py-4 font-bold text-foreground/80">صورة</th>
              <th className="px-6 py-4 font-bold text-foreground/80">اسم الدواء</th>
              <th className="px-6 py-4 font-bold text-foreground/80">التصنيف</th>
              <th className="px-6 py-4 font-bold text-foreground/80">السعر</th>
              <th className="px-6 py-4 font-bold text-foreground/80">الحالة</th>
              <th className="px-6 py-4 font-bold text-foreground/80">إجراءات</th>
            </tr>
          </thead>
          <tbody className="divide-y divide-primary/5">
            {medicines.length === 0 ? (
              <tr>
                <td colSpan={6} className="px-6 py-8 text-center text-gray-500">
                  لا توجد أدوية مضافة حتى الآن.
                </td>
              </tr>
            ) : (
              medicines.map(med => (
                <tr key={med.id} className="hover:bg-primary/5">
                  <td className="px-6 py-4">
                    {med.imageUrl ? (
                      <img src={med.imageUrl} alt={med.name} className="w-12 h-12 object-cover rounded-lg border border-primary/10" />
                    ) : (
                      <div className="w-12 h-12 bg-muted rounded-lg flex items-center justify-center text-muted-foreground text-xs">بدون صورة</div>
                    )}
                  </td>
                  <td className="px-6 py-4 font-bold text-foreground">{med.name}</td>
                  <td className="px-6 py-4 text-muted-foreground">{med.category}</td>
                  <td className="px-6 py-4 text-primary font-bold">{med.price} ج.م</td>
                  <td className="px-6 py-4">
                    <span className={`px-2 py-1 rounded text-xs font-bold ${med.isAvailable ? 'bg-primary/10 text-primary-700' : 'bg-muted text-muted-foreground'}`}>
                      {med.isAvailable ? 'متوفر' : 'نواقص'}
                    </span>
                  </td>
                  <td className="px-6 py-4">
                    <div className="flex items-center gap-3">
                      <button onClick={() => openModal(med)} className="text-blue-600 hover:text-blue-800">
                        <Edit2 className="w-5 h-5" />
                      </button>
                      <button onClick={() => handleDelete(med.id)} className="text-muted-foreground hover:text-foreground">
                        <Trash2 className="w-5 h-5" />
                      </button>
                    </div>
                  </td>
                </tr>
              ))
            )}
          </tbody>
        </table>
      </div>

      {/* Modal */}
      {isModalOpen && (
        <div className="fixed inset-0 bg-black/50 flex items-center justify-center z-50 p-4">
          <div className="bg-white rounded-3xl shadow-xl w-full max-w-lg overflow-hidden">
            <div className="p-6 border-b border-primary/10 flex justify-between items-center bg-muted/30">
              <h2 className="text-xl font-bold text-foreground">{editingMed ? 'تعديل دواء' : 'إضافة دواء جديد'}</h2>
              <button onClick={closeModal} className="text-muted-foreground hover:text-foreground">✕</button>
            </div>
            
            <form onSubmit={handleSubmit} className="p-6 space-y-4">
              <div>
                <label className="block text-sm font-medium text-gray-700 mb-1">اسم الدواء</label>
                <input required type="text" value={name} onChange={e => setName(e.target.value)} className="w-full px-3 py-2 border rounded-lg focus:ring-2 focus:ring-primary outline-none" />
              </div>
              
              <div className="grid grid-cols-2 gap-4">
                <div>
                  <label className="block text-sm font-medium text-gray-700 mb-1">التصنيف</label>
                  <input required type="text" value={category} onChange={e => setCategory(e.target.value)} className="w-full px-3 py-2 border rounded-lg focus:ring-2 focus:ring-primary outline-none" placeholder="مسكن، مضاد حيوي..." />
                </div>
                <div>
                  <label className="block text-sm font-medium text-gray-700 mb-1">السعر (ج.م)</label>
                  <input required type="number" step="0.5" value={price} onChange={e => setPrice(e.target.value)} className="w-full px-3 py-2 border rounded-lg focus:ring-2 focus:ring-primary outline-none" />
                </div>
              </div>

              <div>
                <label className="block text-sm font-medium text-gray-700 mb-1">الوصف</label>
                <textarea required rows={3} value={description} onChange={e => setDescription(e.target.value)} className="w-full px-3 py-2 border rounded-lg focus:ring-2 focus:ring-primary outline-none"></textarea>
              </div>

              <div>
                <label className="block text-sm font-medium text-gray-700 mb-1">رابط الصورة (Image URL) - اختياري</label>
                <input type="url" value={imageUrl} onChange={e => setImageUrl(e.target.value)} className="w-full px-3 py-2 border rounded-lg focus:ring-2 focus:ring-primary outline-none" placeholder="https://example.com/image.jpg" />
              </div>

              <div className="flex items-center gap-2">
                <input type="checkbox" id="isAvail" checked={isAvailable} onChange={e => setIsAvailable(e.target.checked)} className="w-4 h-4 text-primary rounded focus:ring-primary" />
                <label htmlFor="isAvail" className="text-sm font-medium text-gray-700">متوفر في الصيدلية (إزالة التحديد يعني أنه ناقص)</label>
              </div>

              <div className="pt-4 flex gap-3">
                <button type="submit" className="flex-1 bg-primary text-white py-2 rounded-lg font-bold hover:bg-primary/90">
                  حفظ
                </button>
                <button type="button" onClick={closeModal} className="flex-1 bg-gray-100 text-gray-700 py-2 rounded-lg font-bold hover:bg-gray-200">
                  إلغاء
                </button>
              </div>
            </form>
          </div>
        </div>
      )}
    </div>
  );
}
