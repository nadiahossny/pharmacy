const { PrismaClient } = require('@prisma/client');
const prisma = new PrismaClient();

async function main() {
  await prisma.product.deleteMany({});
  
  await prisma.product.createMany({
    data: [
      {
        name: 'Panadol Advance 500mg',
        description: 'مسكن للآلام وخافض للحرارة',
        price: 45.0,
        category: 'Medicine',
        stock: 50,
        isAvailable: true,
        imageUrl: 'https://images.unsplash.com/photo-1584308666744-24d5c474f2ae?w=200&h=200&fit=crop'
      },
      {
        name: 'Augmentin 1g',
        description: 'مضاد حيوي واسع المجال',
        price: 130.0,
        category: 'Medicine',
        stock: 20,
        isAvailable: true,
        imageUrl: 'https://images.unsplash.com/photo-1584308666744-24d5c474f2ae?w=200&h=200&fit=crop'
      },
      {
        name: 'تركيبة نمو الشعر (Hair Regrowth)',
        description: 'تركيبة مخصصة لتحفيز بصيلات الشعر ومنع التساقط',
        price: 250.0,
        category: 'Tarkiba',
        stock: 10,
        isAvailable: true,
        imageUrl: 'https://images.unsplash.com/photo-1608248543803-ba4f8c70ae0b?w=200&h=200&fit=crop'
      },
      {
        name: 'كريم التفتيح الطبيعي',
        description: 'تركيبة خاصة لتفتيح البشرة وتوحيد اللون',
        price: 180.0,
        category: 'Tarkiba',
        stock: 15,
        isAvailable: true,
        imageUrl: 'https://images.unsplash.com/photo-1620916566398-39f1143ab7be?w=200&h=200&fit=crop'
      },
      {
        name: 'جهاز قياس الضغط Omron',
        description: 'جهاز رقمي دقيق لقياس ضغط الدم',
        price: 1500.0,
        category: 'Supply',
        stock: 5,
        isAvailable: true,
        imageUrl: 'https://images.unsplash.com/photo-1631549916768-4119b2e5f926?w=200&h=200&fit=crop'
      }
    ]
  });

  console.log('Seeded 5 test products successfully!');
}

main()
  .catch(e => {
    console.error(e);
    process.exit(1);
  })
  .finally(async () => {
    await prisma.$disconnect();
  });
