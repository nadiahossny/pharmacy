'use client';

import { useState } from 'react';
import { ShoppingCart, X, Trash2 } from 'lucide-react';
import { useCartStore } from '@/lib/store/useCartStore';
import { toast } from 'sonner';

export default function Cart() {
  const [isOpen, setIsOpen] = useState(false);
  const [isCheckingOut, setIsCheckingOut] = useState(false);
  const [customerName, setCustomerName] = useState('');
  const [customerPhone, setCustomerPhone] = useState('');
  const [customerAddress, setCustomerAddress] = useState('');
  const [location, setLocation] = useState<{lat: number, lng: number} | null>(null);
  const [isGettingLocation, setIsGettingLocation] = useState(false);
  const [createAccount, setCreateAccount] = useState(false);
  const isGuest = true; // Mocked guest state

  const cartItems = useCartStore((state) => state.items);
  const removeFromCart = useCartStore((state) => state.removeFromCart);
  const updateQuantity = useCartStore((state) => state.updateQuantity);
  const clearCart = useCartStore((state) => state.clearCart);
  const getTotal = useCartStore((state) => state.getTotal);

  const totalItems = cartItems.reduce((acc, item) => acc + item.quantity, 0);
  const totalAmount = getTotal();

  const handleCheckout = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!customerName || !customerPhone || cartItems.length === 0) {
      toast.error('الرجاء إدخال الاسم ورقم الهاتف والمشتريات');
      return;
    }

    try {
      // 1. Save to Database via API
      const response = await fetch('/api/orders', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          customerName,
          customerPhone,
          customerAddress,
          lat: location?.lat,
          lng: location?.lng,
          totalAmount,
          items: cartItems,
        }),
      });

      if (!response.ok) {
        throw new Error('فشل في إرسال الطلب');
      }

      const orderData = await response.json();
      
      // 2. Construct WhatsApp Message
      const waNumber = '+201113257977'; // Hosny Pharmacies number
      let message = `مرحباً، أود إتمام هذا الطلب:\n\n`;
      message += `رقم الطلب: #${orderData.id.slice(-6).toUpperCase()}\n`;
      message += `الاسم: ${customerName}\n`;
      message += `العنوان: ${customerAddress || 'لم يحدد'}\n`;
      if (location) {
        message += `الموقع على الخريطة: https://www.google.com/maps?q=${location.lat},${location.lng}\n`;
      }
      message += `رقم الهاتف: ${customerPhone}\n\n`;
      message += `المشتريات:\n`;
      
      cartItems.forEach(item => {
        message += `- ${item.name} (${item.quantity}x) = ${item.price * item.quantity} ج.م\n`;
      });
      
      message += `\nالإجمالي: ${totalAmount} ج.م`;

      const waUrl = `https://wa.me/${waNumber.replace('+', '')}?text=${encodeURIComponent(message)}`;

      // 3. Clear cart and Redirect
      clearCart();
      setIsOpen(false);
      window.open(waUrl, '_blank');
      
    } catch (error) {
      toast.error('حدث خطأ أثناء إتمام الطلب');
      console.error(error);
    }
  };

  const handleProceedToCheckout = () => {
    setIsGettingLocation(true);
    if ('geolocation' in navigator) {
      navigator.geolocation.getCurrentPosition(
        (position) => {
          setLocation({ lat: position.coords.latitude, lng: position.coords.longitude });
          setIsGettingLocation(false);
          setIsCheckingOut(true);
        },
        () => {
          toast.error('لم نتمكن من تحديد موقعك، يرجى كتابة العنوان بالتفصيل.');
          setIsGettingLocation(false);
          setIsCheckingOut(true);
        }
      );
    } else {
      setIsCheckingOut(true);
    }
  };

  return (
    <>
      {/* Floating Cart Button */}
      <button
        onClick={() => setIsOpen(true)}
        className="fixed bottom-6 left-6 z-50 rounded-lg bg-primary p-4 text-white shadow-lg shadow-primary/25 transition-transform hover:scale-105 hover:bg-teal-800 active:scale-95"
        aria-label="سلة المشتريات"
      >
        <div className="relative">
          <ShoppingCart size={24} />
          {totalItems > 0 && (
            <span className="absolute -top-3 -right-3 bg-primary text-primary-foreground text-xs font-bold w-6 h-6 rounded-full flex items-center justify-center shadow-sm">
              {totalItems}
            </span>
          )}
        </div>
      </button>

      {/* Cart Drawer */}
      {isOpen && (
        <div className="fixed inset-0 z-50 flex justify-start">
          <div 
            className="absolute inset-0 bg-black/50 backdrop-blur-sm" 
            onClick={() => setIsOpen(false)}
          />
          <div className="relative w-full max-w-md h-full bg-white shadow-2xl flex flex-col z-50 animate-in slide-in-from-left">
            {/* Header */}
            <div className="flex items-center justify-between p-4 border-b border-gray-100">
              <h2 className="text-xl font-bold text-foreground">سلة المشتريات</h2>
              <button onClick={() => setIsOpen(false)} className="p-2 text-gray-500 hover:bg-gray-100 rounded-full">
                <X size={20} />
              </button>
            </div>

            {/* Body */}
            <div className="flex-1 overflow-y-auto p-4">
              {cartItems.length === 0 ? (
                <div className="h-full flex flex-col items-center justify-center text-gray-400">
                  <ShoppingCart size={48} className="mb-4 opacity-20" />
                  <p>السلة فارغة</p>
                </div>
              ) : !isCheckingOut ? (
                <div className="space-y-4">
                  {isGuest && cartItems.length > 0 && (
                    <div className="bg-primary/10 border border-primary/20 rounded-xl p-3 flex flex-col gap-2 items-start justify-center">
                      <span className="text-sm font-bold text-foreground">🎁 وفّر حتى 45.00 ج.م في هذا الطلب!</span>
                      <button className="text-xs bg-primary text-white px-3 py-1.5 rounded-lg font-bold hover:bg-primary/90 active:scale-95 transition-all">
                        تسجيل الدخول لتطبيق الخصم
                      </button>
                    </div>
                  )}
                  {cartItems.map((item) => (
                    <div key={item.id} className="flex items-center justify-between bg-gray-50 p-3 rounded-xl">
                      <div className="flex-1">
                        <h4 className="font-semibold text-foreground">{item.name}</h4>
                        <p className="text-sm text-primary">{item.price} ج.م</p>
                      </div>
                      <div className="flex items-center gap-3 bg-white px-2 py-1 rounded-lg border border-gray-200">
                        <button onClick={() => updateQuantity(item.id, item.quantity - 1)} className="text-gray-500 font-bold px-2">-</button>
                        <span className="font-medium text-foreground">{item.quantity}</span>
                        <button onClick={() => updateQuantity(item.id, item.quantity + 1)} className="px-2 font-bold text-primary">+</button>
                      </div>
                      <button onClick={() => removeFromCart(item.id)} className="text-muted-foreground hover:text-foreground p-1 hover:bg-muted rounded transition-colors">
                        <Trash2 size={16} />
                      </button>
                    </div>
                  ))}
                </div>
              ) : (
                <form id="checkout-form" onSubmit={handleCheckout} className="space-y-4">
                  <div>
                    <label className="block text-sm font-medium text-foreground mb-1">الاسم</label>
                    <input 
                      required 
                      type="text" 
                      value={customerName}
                      onChange={(e) => setCustomerName(e.target.value)}
                      className="w-full rounded-xl border border-input px-4 py-2 focus:outline-none focus:ring-2 focus:ring-primary"
                    />
                  </div>
                  <div>
                    <label className="block text-sm font-medium text-foreground mb-1">رقم الهاتف (واتساب)</label>
                    <input 
                      required 
                      type="tel" 
                      value={customerPhone}
                      onChange={(e) => setCustomerPhone(e.target.value)}
                      className="w-full rounded-xl border border-input px-4 py-2 focus:outline-none focus:ring-2 focus:ring-primary"
                      dir="ltr"
                    />
                  </div>
                  <div>
                    <label className="block text-sm font-medium text-foreground mb-1">العنوان التفصيلي (اختياري)</label>
                    <textarea 
                      value={customerAddress}
                      onChange={(e) => setCustomerAddress(e.target.value)}
                      className="w-full px-4 py-2 border border-input rounded-xl focus:ring-2 focus:ring-primary focus:outline-none h-20 resize-none min-h-[44px]"
                    />
                  </div>
                  {isGuest && (
                    <div className="flex items-start gap-3 mt-4 bg-muted/50 p-3 rounded-xl border border-border">
                      <input 
                        type="checkbox" 
                        id="createAccount"
                        checked={createAccount}
                        onChange={(e) => setCreateAccount(e.target.checked)}
                        className="w-5 h-5 mt-0.5 rounded border-gray-300 text-primary focus:ring-primary"
                      />
                      <label htmlFor="createAccount" className="text-sm font-bold text-foreground cursor-pointer leading-tight">
                        احفظ بياناتي لإنشاء حساب والحصول على خصومات في الطلبات القادمة.
                      </label>
                    </div>
                  )}
                </form>
              )}
            </div>

            {/* Footer */}
            {cartItems.length > 0 && (
              <div className="p-4 border-t border-primary/10 bg-muted/30">
                <div className="flex justify-between items-center mb-4">
                  <span className="text-muted-foreground">الإجمالي:</span>
                  <span className="text-xl font-bold text-foreground">{totalAmount} ج.م</span>
                </div>
                
                {!isCheckingOut ? (
                  <div className="space-y-2">
                    <button 
                      onClick={handleProceedToCheckout}
                      disabled={isGettingLocation}
                      className="w-full bg-[#F4511E] text-white font-bold py-3 rounded-xl hover:bg-[#E64A19] transition-colors disabled:opacity-50 min-h-[44px] shadow-sm flex items-center justify-center gap-2 active:scale-95"
                    >
                      {isGettingLocation ? 'جاري تحديد الموقع...' : 'الاستمرار كضيف'}
                    </button>
                    {isGuest && (
                      <button 
                        onClick={() => toast.info('جاري تحويلك لصفحة تسجيل الدخول')}
                        className="w-full bg-white border-2 border-primary text-primary font-bold py-3 rounded-xl hover:bg-primary/5 transition-colors min-h-[44px] flex items-center justify-center gap-2 active:scale-95"
                      >
                        تسجيل الدخول / إنشاء حساب
                      </button>
                    )}
                  </div>
                ) : (
                  <div className="flex gap-2 mt-4">
                    <button 
                      onClick={() => setIsCheckingOut(false)}
                      className="flex-none bg-muted text-muted-foreground px-4 py-3 rounded-xl font-bold hover:bg-muted/80 transition-colors min-h-[44px]"
                    >
                      رجوع
                    </button>
                    <button 
                      type="submit"
                      form="checkout-form"
                      className="flex-1 bg-[#25D366] text-[#0F172A] font-bold py-3 px-2 rounded-xl hover:bg-[#1B5E20] hover:text-white transition-colors min-h-[44px] flex items-center justify-center gap-2 shadow-sm active:scale-95 text-sm sm:text-base"
                    >
                      <svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round"><path d="M22 16.92v3a2 2 0 0 1-2.18 2 19.79 19.79 0 0 1-8.63-3.07 19.5 19.5 0 0 1-6-6 19.79 19.79 0 0 1-3.07-8.67A2 2 0 0 1 4.11 2h3a2 2 0 0 1 2 1.72 12.84 12.84 0 0 0 .7 2.81 2 2 0 0 1-.45 2.11L8.09 9.91a16 16 0 0 0 6 6l1.27-1.27a2 2 0 0 1 2.11-.45 12.84 12.84 0 0 0 2.81.7A2 2 0 0 1 22 16.92z"/></svg>
                      تأكيد وإرسال لواتساب
                    </button>
                  </div>
                )}
              </div>
            )}
          </div>
        </div>
      )}
    </>
  );
}

