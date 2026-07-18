"use client";

import React, { useState, useEffect } from 'react';
import { Plus, Edit2, Trash2 } from 'lucide-react';
import { toast } from 'sonner';

interface Service {
  id: string;
  name: string;
  description: string;
}

export default function ServicesAdmin() {
  const [services, setServices] = useState<Service[]>([]);
  const [isModalOpen, setIsModalOpen] = useState(false);
  const [editingSrv, setEditingSrv] = useState<Service | null>(null);

  const [name, setName] = useState('');
  const [description, setDescription] = useState('');

  useEffect(() => {
    const saved = localStorage.getItem('pharmacy_services');
    if (saved) {
      setServices(JSON.parse(saved));
    }
  }, []);

  const saveToStorage = (data: Service[]) => {
    localStorage.setItem('pharmacy_services', JSON.stringify(data));
    setServices(data);
  };

  const handleSubmit = (e: React.FormEvent) => {
    e.preventDefault();
    if (editingSrv) {
      const updated = services.map(s => s.id === editingSrv.id ? { ...s, name, description } : s);
      saveToStorage(updated);
      toast.success('تم التعديل بنجاح');
    } else {
      const newSrv: Service = { id: Date.now().toString(), name, description };
      saveToStorage([...services, newSrv]);
      toast.success('تمت الإضافة بنجاح');
    }
    closeModal();
  };

  const handleDelete = (id: string) => {
    if(confirm('هل أنت متأكد من حذف هذه الخدمة؟')) {
      saveToStorage(services.filter(s => s.id !== id));
      toast.success('تم الحذف بنجاح');
    }
  };

  const openModal = (srv?: Service) => {
    if (srv) {
      setEditingSrv(srv);
      setName(srv.name);
      setDescription(srv.description);
    } else {
      setEditingSrv(null);
      setName('');
      setDescription('');
    }
    setIsModalOpen(true);
  };

  const closeModal = () => setIsModalOpen(false);

  return (
    <div>
      <div className="flex justify-between items-center mb-8">
        <div>
          <h1 className="text-2xl font-bold text-gray-900">إدارة الخدمات</h1>
          <p className="text-gray-500 text-sm mt-1">الخدمات التي تقدمها الصيدلية</p>
        </div>
        <button onClick={() => openModal()} className="bg-primary text-white px-4 py-2 rounded-lg flex items-center gap-2 hover:bg-primary/90">
          <Plus className="w-5 h-5" />
          <span>إضافة خدمة</span>
        </button>
      </div>

      <div className="bg-white rounded-xl shadow-sm border border-gray-100 overflow-hidden">
        <table className="w-full text-right">
          <thead className="bg-gray-50 border-b border-gray-100">
            <tr>
              <th className="px-6 py-4 font-bold text-gray-700">اسم الخدمة</th>
              <th className="px-6 py-4 font-bold text-gray-700">الوصف</th>
              <th className="px-6 py-4 font-bold text-gray-700 w-32">إجراءات</th>
            </tr>
          </thead>
          <tbody className="divide-y divide-gray-100">
            {services.length === 0 ? (
              <tr><td colSpan={3} className="px-6 py-8 text-center text-gray-500">لا توجد خدمات مضافة.</td></tr>
            ) : (
              services.map(srv => (
                <tr key={srv.id} className="hover:bg-gray-50/50">
                  <td className="px-6 py-4 font-bold text-gray-900">{srv.name}</td>
                  <td className="px-6 py-4 text-gray-500">{srv.description}</td>
                  <td className="px-6 py-4">
                    <div className="flex items-center gap-3">
                      <button onClick={() => openModal(srv)} className="text-blue-600 hover:text-blue-800"><Edit2 className="w-5 h-5" /></button>
                      <button onClick={() => handleDelete(srv.id)} className="text-muted-foreground hover:text-foreground">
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
              <h2 className="text-xl font-bold">{editingSrv ? 'تعديل الخدمة' : 'إضافة خدمة جديدة'}</h2>
              <button onClick={closeModal} className="text-gray-500">✕</button>
            </div>
            <form onSubmit={handleSubmit} className="p-6 space-y-4">
              <div>
                <label className="block text-sm font-medium mb-1">اسم الخدمة</label>
                <input required type="text" value={name} onChange={e => setName(e.target.value)} className="w-full px-3 py-2 border rounded-lg focus:ring-2 focus:ring-primary outline-none" />
              </div>
              <div>
                <label className="block text-sm font-medium mb-1">وصف مختصر</label>
                <input required type="text" value={description} onChange={e => setDescription(e.target.value)} className="w-full px-3 py-2 border rounded-lg focus:ring-2 focus:ring-primary outline-none" />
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
