"use client";

import React, { useState, useEffect } from 'react';
import { Plus, Edit2, Trash2, Star } from 'lucide-react';
import { toast } from 'sonner';

interface Review {
  id: string;
  reviewerName: string;
  rating: number;
  text: string;
}

export default function ReviewsAdmin() {
  const [reviews, setReviews] = useState<Review[]>([]);
  const [isModalOpen, setIsModalOpen] = useState(false);
  const [editingRev, setEditingRev] = useState<Review | null>(null);

  const [reviewerName, setReviewerName] = useState('');
  const [rating, setRating] = useState(5);
  const [text, setText] = useState('');

  useEffect(() => {
    const saved = localStorage.getItem('pharmacy_reviews');
    if (saved) {
      setReviews(JSON.parse(saved));
    }
  }, []);

  const saveToStorage = (data: Review[]) => {
    localStorage.setItem('pharmacy_reviews', JSON.stringify(data));
    setReviews(data);
  };

  const handleSubmit = (e: React.FormEvent) => {
    e.preventDefault();
    if (editingRev) {
      const updated = reviews.map(r => r.id === editingRev.id ? { ...r, reviewerName, rating, text } : r);
      saveToStorage(updated);
      toast.success('تم التعديل بنجاح');
    } else {
      const newRev: Review = { id: Date.now().toString(), reviewerName, rating, text };
      saveToStorage([...reviews, newRev]);
      toast.success('تمت الإضافة بنجاح');
    }
    closeModal();
  };

  const handleDelete = (id: string) => {
    if(confirm('هل أنت متأكد من حذف هذا التقييم؟')) {
      saveToStorage(reviews.filter(r => r.id !== id));
      toast.success('تم الحذف بنجاح');
    }
  };

  const openModal = (rev?: Review) => {
    if (rev) {
      setEditingRev(rev);
      setReviewerName(rev.reviewerName);
      setRating(rev.rating);
      setText(rev.text);
    } else {
      setEditingRev(null);
      setReviewerName('');
      setRating(5);
      setText('');
    }
    setIsModalOpen(true);
  };

  const closeModal = () => setIsModalOpen(false);

  return (
    <div>
      <div className="flex justify-between items-center mb-8">
        <div>
          <h1 className="text-2xl font-bold text-gray-900">إدارة التقييمات</h1>
          <p className="text-gray-500 text-sm mt-1">آراء العملاء المعروضة على الموقع</p>
        </div>
        <button onClick={() => openModal()} className="bg-primary text-white px-4 py-2 rounded-lg flex items-center gap-2 hover:bg-primary/90">
          <Plus className="w-5 h-5" />
          <span>إضافة تقييم</span>
        </button>
      </div>

      <div className="bg-white rounded-xl shadow-sm border border-gray-100 overflow-hidden">
        <table className="w-full text-right">
          <thead className="bg-gray-50 border-b border-gray-100">
            <tr>
              <th className="px-6 py-4 font-bold text-gray-700">اسم العميل</th>
              <th className="px-6 py-4 font-bold text-gray-700">التقييم</th>
              <th className="px-6 py-4 font-bold text-gray-700">النص</th>
              <th className="px-6 py-4 font-bold text-gray-700 w-32">إجراءات</th>
            </tr>
          </thead>
          <tbody className="divide-y divide-gray-100">
            {reviews.length === 0 ? (
              <tr><td colSpan={4} className="px-6 py-8 text-center text-gray-500">لا توجد تقييمات مضافة.</td></tr>
            ) : (
              reviews.map(rev => (
                <tr key={rev.id} className="hover:bg-gray-50/50">
                  <td className="px-6 py-4 font-bold text-gray-900">{rev.reviewerName}</td>
                  <td className="px-6 py-4 text-accent flex gap-1">
                    {[...Array(rev.rating)].map((_, i) => <Star key={i} className="w-4 h-4 fill-current" />)}
                  </td>
                  <td className="px-6 py-4 text-gray-500 truncate max-w-xs">{rev.text}</td>
                  <td className="px-6 py-4">
                    <div className="flex items-center gap-3">
                      <button onClick={() => openModal(rev)} className="text-blue-600 hover:text-blue-800"><Edit2 className="w-5 h-5" /></button>
                      <button onClick={() => handleDelete(rev.id)} className="text-muted-foreground hover:text-foreground">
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

      {isModalOpen && (
        <div className="fixed inset-0 bg-black/50 flex items-center justify-center z-50 p-4">
          <div className="bg-white rounded-xl shadow-xl w-full max-w-lg overflow-hidden">
            <div className="p-6 border-b border-gray-100 flex justify-between items-center">
              <h2 className="text-xl font-bold">{editingRev ? 'تعديل تقييم' : 'إضافة تقييم جديد'}</h2>
              <button onClick={closeModal} className="text-gray-500">✕</button>
            </div>
            <form onSubmit={handleSubmit} className="p-6 space-y-4">
              <div>
                <label className="block text-sm font-medium mb-1">اسم العميل</label>
                <input required type="text" value={reviewerName} onChange={e => setReviewerName(e.target.value)} className="w-full px-3 py-2 border rounded-lg focus:ring-2 focus:ring-primary outline-none" />
              </div>
              <div>
                <label className="block text-sm font-medium mb-1">التقييم (من 1 لـ 5)</label>
                <input required type="number" min="1" max="5" value={rating} onChange={e => setRating(parseInt(e.target.value))} className="w-full px-3 py-2 border rounded-lg focus:ring-2 focus:ring-primary outline-none" />
              </div>
              <div>
                <label className="block text-sm font-medium mb-1">نص التقييم</label>
                <textarea required rows={3} value={text} onChange={e => setText(e.target.value)} className="w-full px-3 py-2 border rounded-lg focus:ring-2 focus:ring-primary outline-none" />
              </div>
              <div className="pt-4 flex gap-3">
                <button type="submit" className="flex-1 bg-primary text-white py-2 rounded-lg font-bold">حفظ</button>
                <button type="button" onClick={closeModal} className="flex-1 bg-gray-100 text-gray-700 py-2 rounded-lg font-bold">إلغاء</button>
              </div>
            </form>
          </div>
        </div>
      )}
    </div>
  );
}
