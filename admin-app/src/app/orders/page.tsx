'use client';

import { useEffect, useState } from 'react';
import { Package, Clock, CheckCircle, XCircle, MapPin } from 'lucide-react';
import { toast } from 'sonner';

interface OrderItem {
  id: string;
  medicineName: string;
  quantity: number;
  price: number;
}

interface Order {
  id: string;
  customerName: string;
  customerPhone: string;
  customerAddress: string | null;
  status: string;
  totalAmount: number;
  lat?: number | null;
  lng?: number | null;
  createdAt: string;
  items: OrderItem[];
}

export default function AdminOrdersPage() {
  const [orders, setOrders] = useState<Order[]>([]);
  const [loading, setLoading] = useState(true);

  const fetchOrders = async () => {
    try {
      const res = await fetch('/api/orders');
      if (res.ok) {
        const data = await res.json();
        setOrders(data);
      }
    } catch (error) {
      console.error('Failed to fetch orders', error);
      toast.error('فشل في تحميل الطلبات');
    } finally {
      setLoading(false);
    }
  };

  useEffect(() => {
    fetchOrders();
  }, []);

  const handleUpdateStatus = async (id: string, newStatus: string) => {
    try {
      const res = await fetch(`/api/orders/${id}`, {
        method: 'PATCH',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ status: newStatus }),
      });

      if (res.ok) {
        toast.success('تم تحديث حالة الطلب');
        fetchOrders(); // Refresh orders
      } else {
        toast.error('فشل في تحديث الحالة');
      }
    } catch (error) {
      console.error(error);
      toast.error('حدث خطأ');
    }
  };

  const getStatusBadge = (status: string) => {
    switch (status) {
      case 'PENDING':
        return <span className="flex items-center gap-1 bg-muted/50 text-foreground px-3 py-1 rounded-full text-xs font-bold"><Clock size={14} /> قيد الانتظار</span>;
      case 'PROCESSING':
        return <span className="flex items-center gap-1 bg-primary/10 text-primary-700 px-3 py-1 rounded-full text-xs font-bold"><Package size={14} /> جاري التجهيز</span>;
      case 'DELIVERED':
        return <span className="flex items-center gap-1 bg-accent/20 text-accent-800 px-3 py-1 rounded-full text-xs font-bold"><CheckCircle size={14} /> تم التوصيل</span>;
      case 'CANCELLED':
        return <span className="flex items-center gap-1 bg-muted text-muted-foreground px-3 py-1 rounded-full text-xs font-bold"><XCircle size={14} /> ملغي</span>;
      default:
        return <span className="bg-muted text-foreground px-3 py-1 rounded-full text-xs font-bold">{status}</span>;
    }
  };

  if (loading) {
    return <div className="p-8 text-center text-gray-500">جاري التحميل...</div>;
  }

  return (
    <div className="p-8">
      <div className="flex justify-between items-center mb-8">
        <div>
          <h1 className="text-3xl font-bold text-foreground">إدارة الطلبات</h1>
          <p className="text-muted-foreground mt-2">عرض وإدارة طلبات العملاء من واتساب</p>
        </div>
      </div>

      <div className="bg-white rounded-3xl shadow-[0_4px_20px_rgba(163,196,243,0.1)] border border-primary/10 overflow-hidden">
        {orders.length === 0 ? (
          <div className="p-12 text-center text-gray-500">
            <Package size={48} className="mx-auto mb-4 opacity-20" />
            <p>لا توجد طلبات حتى الآن</p>
          </div>
        ) : (
          <div className="overflow-x-auto">
            <table className="w-full text-right border-collapse">
              <thead>
                <tr className="bg-muted/40 border-b border-primary/10">
                  <th className="p-4 font-bold text-foreground/80">رقم الطلب</th>
                  <th className="p-4 font-bold text-foreground/80">العميل</th>
                  <th className="p-4 font-bold text-foreground/80">التفاصيل</th>
                  <th className="p-4 font-bold text-foreground/80">الإجمالي</th>
                  <th className="p-4 font-bold text-foreground/80">الحالة</th>
                  <th className="p-4 font-bold text-foreground/80">إجراءات</th>
                </tr>
              </thead>
              <tbody className="divide-y divide-gray-100">
                {orders.map((order) => (
                  <tr key={order.id} className="hover:bg-primary/5 transition-colors">
                    <td className="p-4 align-top">
                      <span className="font-mono text-muted-foreground">#{order.id.slice(-6).toUpperCase()}</span>
                      <div className="text-xs text-muted-foreground/70 mt-1" dir="ltr">
                        {new Date(order.createdAt).toLocaleString('ar-EG', {
                          year: 'numeric',
                          month: 'numeric',
                          day: 'numeric',
                          hour: '2-digit',
                          minute: '2-digit',
                          second: '2-digit',
                        })}
                      </div>
                    </td>
                    <td className="p-4 align-top">
                      <div className="font-bold text-foreground">{order.customerName}</div>
                      <div className="text-sm text-gray-500 dir-ltr text-right">{order.customerPhone}</div>
                      {order.customerAddress && (
                        <div className="text-xs text-gray-400 mt-1">{order.customerAddress}</div>
                      )}
                      {order.lat && order.lng && (
                        <a 
                          href={`https://www.google.com/maps?q=${order.lat},${order.lng}`} 
                          target="_blank" 
                          rel="noreferrer"
                          className="inline-flex items-center gap-1 mt-2 text-xs font-bold text-primary hover:underline bg-primary/10 px-2 py-1 rounded"
                        >
                          <MapPin size={12} />
                          عرض على الخريطة
                        </a>
                      )}
                    </td>
                    <td className="p-4 align-top">
                      <ul className="text-sm text-foreground/80 list-disc list-inside">
                        {order.items.map((item) => (
                          <li key={item.id}>
                            {item.medicineName} <span className="text-muted-foreground">({item.quantity}x)</span>
                          </li>
                        ))}
                      </ul>
                    </td>
                    <td className="p-4 align-top font-bold text-primary">
                      {order.totalAmount} ج.م
                    </td>
                    <td className="p-4 align-top">
                      {getStatusBadge(order.status)}
                    </td>
                    <td className="p-4 align-top">
                      <select
                        value={order.status}
                        onChange={(e) => handleUpdateStatus(order.id, e.target.value)}
                        className="bg-white border border-gray-200 text-sm rounded-lg focus:ring-primary-500 focus:border-primary-500 block w-full p-2"
                      >
                        <option value="PENDING">قيد الانتظار</option>
                        <option value="PROCESSING">جاري التجهيز</option>
                        <option value="DELIVERED">تم التوصيل</option>
                        <option value="CANCELLED">إلغاء الطلب</option>
                      </select>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </div>
    </div>
  );
}

