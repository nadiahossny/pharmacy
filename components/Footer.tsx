import React from 'react';
import { MapPin, Clock, Phone, MessageCircle } from 'lucide-react';

export default function Footer() {
  return (
    <footer className="mt-auto border-t border-border bg-slate-950 text-slate-100" id="contact">
      <div className="container mx-auto px-4 pb-28 pt-14 md:py-14">
        <div className="grid grid-cols-1 gap-10 lg:grid-cols-[0.9fr_1.1fr] lg:items-stretch">
          
          <div>
            <p className="text-sm font-black text-teal-300">صيدلية حسني محمد علي</p>
            <h2 className="mb-7 mt-2 text-3xl font-black text-white">الفرع والتواصل</h2>
            <div className="space-y-5">
              <div className="flex items-start gap-4 rounded-lg border border-white/10 bg-white/[0.03] p-4">
                <div className="flex h-11 w-11 flex-shrink-0 items-center justify-center rounded-lg bg-white/10">
                  <MapPin className="text-teal-300" />
                </div>
                <div>
                  <h3 className="mb-1 text-lg font-black">العنوان</h3>
                  <a href="https://maps.google.com/?q=شارع+٤٥،+العصافرة+الإسكندرية" target="_blank" rel="noopener noreferrer" className="block font-semibold leading-relaxed text-slate-300 transition-colors hover:text-teal-300">
                    شارع ٤٥، العصافرة / ميامي<br />
                    الإسكندرية، مصر
                  </a>
                </div>
              </div>

              <div className="flex items-start gap-4 rounded-lg border border-white/10 bg-white/[0.03] p-4">
                <div className="flex h-11 w-11 flex-shrink-0 items-center justify-center rounded-lg bg-white/10">
                  <Clock className="text-teal-300" />
                </div>
                <div>
                  <h3 className="mb-1 text-lg font-black">مواعيد العمل</h3>
                  <p className="font-semibold text-slate-300">
                    السبت – الخميس: ٩ صباحاً – ١١ مساءً<br />
                    الجمعة: ١ ظهراً – ١٠ مساءً
                  </p>
                </div>
              </div>

              <div className="flex items-start gap-4 rounded-lg border border-white/10 bg-white/[0.03] p-4">
                <div className="flex h-11 w-11 flex-shrink-0 items-center justify-center rounded-lg bg-white/10">
                  <Phone className="text-teal-300" />
                </div>
                <div>
                  <h3 className="mb-1 text-lg font-black">رقم الهاتف</h3>
                  <a href="tel:+201113257977" className="mb-3 block font-semibold text-slate-300 transition-colors hover:text-teal-300" dir="ltr">
                    +201113257977
                  </a>
                  <a href="https://wa.me/201113257977" target="_blank" rel="noopener noreferrer" className="inline-flex min-h-10 items-center gap-2 rounded-lg bg-[#25D366] px-4 py-2 text-sm font-black text-slate-950 transition-colors hover:bg-[#1faf54]">
                    <MessageCircle size={17} />
                    تواصل عبر واتساب
                  </a>
                </div>
              </div>
            </div>
          </div>

          <div className="relative min-h-[360px] overflow-hidden rounded-lg bg-slate-900 shadow-2xl">
            <iframe 
              src="https://www.google.com/maps/embed?pb=!1m18!1m12!1m3!1d3411.393457193627!2d30.015694275350805!3d31.237276361099688!2m3!1f0!2f0!3f0!3m2!1i1024!2i768!4f13.1!3m3!1m2!1s0x14f5d070b4a49c95%3A0xc3b5ab941ab22bfa!2z2LTYp9ix2LkgNDXYjCDYp9mE2LnYtdin2YHYsdipINio2K3YsdmK2Iwg2YLYs9mFINin2YTZhdmG2KrYstmHINir2KfZhtmK2Iwg2YXYrdin2YHYuNipINin2YTYpdmD2LPZhtiv2LHZitip!5e0!3m2!1sar!2seg!4v1718000000000!5m2!1sar!2seg" 
              width="100%" 
              height="100%" 
              style={{ border: 0 }} 
              allowFullScreen 
              loading="lazy" 
              referrerPolicy="no-referrer-when-downgrade"
              className="absolute inset-0"
              title="موقع الصيدلية"
            ></iframe>
          </div>

        </div>
      </div>
      
      <div className="flex flex-col items-center justify-center border-t border-slate-800 px-4 py-6 text-sm font-semibold text-slate-400">
        <p>© {new Date().getFullYear()} صيدلية حسني محمد علي — صُنع بـ ❤ في إسكندرية.</p>
      </div>
    </footer>
  );
}
