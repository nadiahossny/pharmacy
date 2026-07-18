import Header from '@/components/Header';
import CategoryNav from '@/components/CategoryNav';
import ProductRow from '@/components/ProductRow';
import PrescriptionUpload from '@/components/PrescriptionUpload';
import Cart from '@/components/Cart';
import Footer from '@/components/Footer';
import ReviewForm from '@/components/ReviewForm';
import { Camera, CheckCircle2, Clock3, MessageCircle, ShieldCheck, Star, Truck } from 'lucide-react';

const heroStats = [
  { label: 'تجهيز روشتة', value: '١٥ دقيقة' },
  { label: 'مراجعة صيدلي', value: 'مجانية' },
  { label: 'طلبات واتساب', value: '٢٤/٧' },
];

const careSteps = [
  { title: 'ابعت الروشتة', text: 'صورة واضحة أو رسالة باسم الدواء.', icon: Camera },
  { title: 'نراجع ونأكد', text: 'صيدلي يتأكد من الطلب والبدائل المتاحة.', icon: ShieldCheck },
  { title: 'نوصل لبابك', text: 'تأكيد نهائي على واتساب ثم التوصيل.', icon: Truck },
];

const reviews = [
  { name: 'أحمد محمود', text: 'خدمة ممتازة وتوصيل سريع للأدوية.', rating: 5 },
  { name: 'سارة خالد', text: 'التركيبات الطبية ممتازة جداً وتأثيرها فعال.', rating: 5 },
  { name: 'محمد علي', text: 'أفضل صيدلية في المنطقة، شكراً لكم.', rating: 4 },
];

export default function Home() {
  return (
    <div className="flex min-h-screen flex-col bg-background">
      <Header />
      <main className="flex-grow">
        <section className="relative isolate overflow-hidden bg-slate-950 text-white">
          <img
            src="https://images.unsplash.com/photo-1586015555751-63c29b8cd2eb?auto=format&fit=crop&w=1800&q=80"
            alt="صيدلي يجهز طلبات داخل الصيدلية"
            className="absolute inset-0 -z-10 h-full w-full object-cover opacity-[0.42]"
          />
          <div className="absolute inset-0 -z-10 bg-gradient-to-l from-slate-950 via-slate-950/82 to-slate-950/45" />

          <div className="container mx-auto grid min-h-[620px] items-center gap-10 px-4 py-16 lg:grid-cols-[1fr_420px]">
            <div className="max-w-3xl">
              <div className="mb-5 inline-flex items-center gap-2 rounded-full border border-white/15 bg-white/10 px-3 py-1.5 text-sm font-black backdrop-blur">
                <Clock3 size={17} className="text-teal-200" />
                تجهيز سريع وروشتات واتساب في الإسكندرية
              </div>
              <h1 className="max-w-4xl text-balance text-4xl font-black leading-tight tracking-normal md:text-6xl">
                صيدلية حسني محمد علي
              </h1>
              <p className="mt-5 max-w-2xl text-balance text-lg font-semibold leading-8 text-slate-200">
                اطلب أدويتك، التركيبات العلاجية، والمستلزمات الطبية من مكان واحد. راحة الطلب أونلاين مع مراجعة صيدلي قبل التأكيد.
              </p>

              <div className="mt-8 flex flex-col gap-3 sm:flex-row">
                <a href="https://wa.me/201113257977?text=%D9%85%D8%B1%D8%AD%D8%A8%D8%A7%D9%8B%D8%8C%20%D8%A3%D8%B1%D9%8A%D8%AF%20%D8%B5%D8%B1%D9%81%20%D8%B1%D9%88%D8%B4%D8%AA%D8%A9" target="_blank" rel="noreferrer" className="inline-flex min-h-12 items-center justify-center gap-2 rounded-lg bg-[#25D366] px-6 text-base font-black text-slate-950 transition-colors hover:bg-[#1faf54]">
                  <MessageCircle size={20} />
                  ابعت الروشتة الآن
                </a>
                <a href="#medicines" className="inline-flex min-h-12 items-center justify-center rounded-lg border border-white/25 bg-white/10 px-6 text-base font-black text-white backdrop-blur transition-colors hover:bg-white/20">
                  تصفح المنتجات
                </a>
              </div>

              <div className="mt-10 grid max-w-2xl grid-cols-3 gap-3">
                {heroStats.map((stat) => (
                  <div key={stat.label} className="rounded-lg border border-white/15 bg-white/10 p-4 backdrop-blur">
                    <p className="text-2xl font-black text-white">{stat.value}</p>
                    <p className="mt-1 text-xs font-bold text-slate-300">{stat.label}</p>
                  </div>
                ))}
              </div>
            </div>

            <div className="rounded-lg border border-white/15 bg-white/95 p-5 text-slate-950 shadow-2xl">
              <p className="text-sm font-black text-primary">طلب سريع</p>
              <h2 className="mt-1 text-2xl font-black">اختر طريقة الطلب</h2>
              <div className="mt-5 space-y-3">
                {careSteps.map((step) => (
                  <div key={step.title} className="flex items-start gap-3 rounded-lg border border-border bg-slate-50 p-4">
                    <div className="flex h-10 w-10 shrink-0 items-center justify-center rounded-lg bg-primary text-white">
                      <step.icon size={20} />
                    </div>
                    <div>
                      <h3 className="font-black text-slate-950">{step.title}</h3>
                      <p className="mt-1 text-sm font-semibold leading-6 text-muted-foreground">{step.text}</p>
                    </div>
                  </div>
                ))}
              </div>
              <div className="mt-5 rounded-lg bg-accent p-4 text-sm font-bold leading-6 text-accent-foreground">
                للأدوية الحساسة أو البدائل، هنراجع التفاصيل معك قبل تأكيد الطلب.
              </div>
            </div>
          </div>
        </section>

        <section className="border-b border-border bg-white py-6">
          <PrescriptionUpload />
        </section>

        <section className="py-8">
          <CategoryNav />
        </section>

        <section className="bg-slate-50 py-8">
          <div className="container mx-auto px-4">
            <div className="grid gap-4 md:grid-cols-3">
              {[
                { title: 'صيدلي متاح للمراجعة', text: 'استفسر عن الجرعات والبدائل قبل تأكيد الطلب.', icon: CheckCircle2 },
                { title: 'تركيبات علاجية', text: 'تحضير خاص للحالات الجلدية والشعر تحت إشراف الصيدلية.', icon: ShieldCheck },
                { title: 'توصيل محلي أسرع', text: 'خدمة مركزة حول العصافرة، ميامي، والمناطق القريبة.', icon: Truck },
              ].map((item) => (
                <div key={item.title} className="flex items-start gap-4 rounded-lg border border-border bg-white p-5">
                  <div className="flex h-11 w-11 shrink-0 items-center justify-center rounded-lg bg-teal-50 text-primary">
                    <item.icon size={21} />
                  </div>
                  <div>
                    <h3 className="font-black text-slate-950">{item.title}</h3>
                    <p className="mt-1 text-sm font-semibold leading-6 text-muted-foreground">{item.text}</p>
                  </div>
                </div>
              ))}
            </div>
          </div>
        </section>
        
        <div className="pb-16 md:pb-24">
          <section className="py-8" id="bestsellers">
            <ProductRow title="الأكثر طلباً اليوم" />
          </section>

          <section className="border-y border-border bg-white py-8" id="medicines">
            <ProductRow title="أدوية روشتة" filterCategory="Medicine" />
          </section>

          <section className="bg-[#F7FBFA] py-8" id="tarkeebat">
            <ProductRow title="تركيبات علاجية" filterCategory="Tarkiba" />
          </section>

          <section className="border-y border-border bg-white py-8" id="supplies">
            <ProductRow title="مستلزمات طبية" filterCategory="Supply" />
          </section>
          
          <section className="container mx-auto px-4 py-16" id="reviews">
            <div className="mb-9 flex flex-col gap-3 md:flex-row md:items-end md:justify-between">
              <div>
                <p className="text-sm font-black text-primary">تجارب العملاء</p>
                <h2 className="mt-1 text-3xl font-black text-slate-950">آراء عملائنا</h2>
              </div>
              <p className="max-w-xl text-sm font-semibold leading-6 text-muted-foreground">
                تقييمات مختصرة من عملاء تعاملوا مع خدمة الطلب والتوصيل والتركيبات.
              </p>
            </div>
            <div className="grid gap-4 md:grid-cols-3">
              {reviews.map((review) => (
                <div key={review.name} className="rounded-lg border border-border bg-white p-6 shadow-sm">
                  <div className="mb-4 flex text-amber-400">
                    {[...Array(review.rating)].map((_, j) => <Star key={j} className="h-5 w-5 fill-current" />)}
                  </div>
                  <p className="mb-6 font-semibold leading-7 text-slate-600">&ldquo;{review.text}&rdquo;</p>
                  <p className="text-sm font-black text-slate-950">{review.name}</p>
                </div>
              ))}
            </div>
            
            <ReviewForm />
          </section>
        </div>
      </main>

      <Footer />
      
      <Cart />
    </div>
  );
}
