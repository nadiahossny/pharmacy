'use client';

import React, { useState, useEffect } from 'react';
import Header from '@/components/Header';
import Footer from '@/components/Footer';
import Cart from '@/components/Cart';
import { Package, Clock, CheckCircle, XCircle } from 'lucide-react';
import Link from 'next/link';

interface OrderItem {
  id: string;
  medicineName: string;
  quantity: number;
  price: number;
}

interface Order {
  id: string;
  status: string;
  totalAmount: number;
  createdAt: string;
  items: OrderItem[];
}

export default function MyOrdersPage() {
  const [orders, setOrders] = useState<Order[]>([]);
  const [loading, setLoading] = useState(true);
  const [phone, setPhone] = useState('');

  useEffect(() => {
    const savedProfile = localStorage.getItem('pharmacy_customer_profile');
    if (savedProfile) {
      const parsed = JSON.parse(savedProfile);
      if (parsed.phone) {
        setPhone(parsed.phone);
        fetchOrders(parsed.phone);
      } else {
        setLoading(false);
      }
    } else {
      setLoading(false);
    }
  }, []);

  const fetchOrders = async (userPhone: string) => {
    try {
      const res = await fetch(`/api/my-orders?phone=${encodeURIComponent(userPhone)}`);
      if (res.ok) {
        const data = await res.json();
        setOrders(data);
      }
    } catch (error) {
      console.error('Failed to fetch orders', error);
    } finally {
      setLoading(false);
    }
  };

  const getStatusDisplay = (status: string) => {
    switch(status) {
      case 'PENDING': return { text: 'قيد المراجعة', color: 'text-yellow-600 bg-yellow-100', icon: <Clock size={16} /> };
      case 'PROCESSING': return { text: 'جاري التجهيز', color: 'text-blue-600 bg-blue-100', icon: <Package size={16} /> };
      case 'DELIVERED': return { text: 'تم التوصيل', color: 'text-green-600 bg-green-100', icon: <CheckCircle size={16} /> };
      case 'CANCELLED': return { text: 'ملغي', color: 'text-red-600 bg-red-100', icon: <XCircle size={16} /> };
      default: return { text: status, color: 'text-gray-600 bg-gray-100', icon: <Package size={16} /> };
    }
  };

  return (
    <div className="min-h-screen flex flex-col bg-background">
      <Header />
      
      <main className="flex-grow container mx-auto px-4 py-8 md:py-16">
        <div className="max-w-4xl mx-auto">
          <div className="flex items-center gap-4 mb-8">
            <h1 className="text-3xl font-extrabold text-foreground">طلباتي</h1>
          </div>

          {!phone ? (
            <div className="bg-white rounded-3xl p-10 text-center shadow-sm border border-primary/10">
              <Package size={48} className="mx-auto text-muted-foreground mb-4" />
              <h2 className="text-xl font-bold text-foreground mb-2">قم بإعداد حسابك أولاً</h2>
              <p className="text-muted-foreground mb-6">لعرض طلباتك السابقة، يرجى حفظ رقم هاتفك في صفحة الحساب.</p>
              <Link href="/profile" className="inline-flex bg-primary text-white font-bold px-6 py-3 rounded-xl hover:bg-teal-800 transition-colors">
                الذهاب إلى إعدادات الحساب
              </Link>
            </div>
          ) : loading ? (
            <div className="text-center py-20 text-muted-foreground">جاري تحميل الطلبات...</div>
          ) : orders.length === 0 ? (
            <div className="bg-white rounded-3xl p-10 text-center shadow-sm border border-primary/10">
              <Package size={48} className="mx-auto text-muted-foreground mb-4 opacity-30" />
              <h2 className="text-xl font-bold text-foreground mb-2">لا توجد طلبات</h2>
              <p className="text-muted-foreground">لم تقم بإجراء أي طلبات باستخدام هذا الرقم ({phone}).</p>
            </div>
          ) : (
            <div className="space-y-6">
              {orders.map((order) => {
                const statusInfo = getStatusDisplay(order.status);
                return (
                  <div key={order.id} className="bg-white rounded-3xl p-6 shadow-sm border border-primary/10">
                    <div className="flex flex-col md:flex-row md:items-center justify-between border-b border-muted pb-4 mb-4 gap-4">
                      <div>
                        <span className="text-muted-foreground text-sm">رقم الطلب</span>
                        <div className="font-bold text-foreground font-mono">#{order.id.slice(-6).toUpperCase()}</div>
                      </div>
                      <div>
                        <span className="text-muted-foreground text-sm">التاريخ</span>
                        <div className="font-bold text-foreground">{new Date(order.createdAt).toLocaleDateString('ar-EG')}</div>
                      </div>
                      <div>
                        <span className="text-muted-foreground text-sm">الإجمالي</span>
                        <div className="font-bold text-primary text-lg">{order.totalAmount} ج.م</div>
                      </div>
                      <div>
                        <div className={`flex items-center gap-2 px-3 py-1.5 rounded-lg font-bold text-sm ${statusInfo.color}`}>
                          {statusInfo.icon}
                          {statusInfo.text}
                        </div>
                      </div>
                    </div>
                    
                    <div>
                      <h4 className="font-bold text-foreground mb-3">المنتجات:</h4>
                      <ul className="space-y-2">
                        {order.items.map((item, idx) => (
                          <li key={idx} className="flex justify-between items-center text-sm">
                            <span className="text-foreground">
                              <span className="text-primary font-bold ml-2">{item.quantity}x</span> 
                              {item.medicineName}
                            </span>
                            <span className="text-muted-foreground font-medium">{item.price * item.quantity} ج.م</span>
                          </li>
                        ))}
                      </ul>
                    </div>
                  </div>
                );
              })}
            </div>
          )}
        </div>
      </main>

      <Footer />
      <Cart />
    </div>
  );
}
