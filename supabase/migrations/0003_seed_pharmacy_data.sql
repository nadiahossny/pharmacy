-- ============================================================================
-- Migration: 0003_seed_pharmacy_data.sql
-- Seed standard Egyptian/MENA pharmacy medicines, substitutes, and inventory
-- ============================================================================

insert into public.medicines (id, name, name_ar, generic_name, category, dosage_form, barcode, shelf_location, price, cost_price, stock_quantity, min_stock_alert, requires_prescription)
values
  ('11111111-1111-1111-1111-111111111101', 'Panadol Extra 500mg/65mg', 'بنادول إكسترا أقراص', 'Paracetamol + Caffeine', 'Analgesic', 'Tablets', '6221234001', 'A-01-Top', 45.00, 36.00, 120, 20, false),
  ('11111111-1111-1111-1111-111111111102', 'Cetafen 500mg/65mg', 'سيتافين أقراص', 'Paracetamol + Caffeine', 'Analgesic', 'Tablets', '6221234002', 'A-01-Mid', 30.00, 24.00, 45, 15, false),
  ('11111111-1111-1111-1111-111111111103', 'Adol Extra', 'أدول إكسترا', 'Paracetamol + Caffeine', 'Analgesic', 'Tablets', '6221234003', 'A-01-Bottom', 35.00, 28.00, 12, 10, false),
  ('11111111-1111-1111-1111-111111111104', 'Augmentin 1g', 'أوجمنتين 1 جم أقراص', 'Amoxicillin + Clavulanic Acid', 'Antibiotic', 'Tablets', '6221234004', 'B-03-Top', 115.00, 92.00, 24, 10, true),
  ('11111111-1111-1111-1111-111111111105', 'Curam 1g', 'كيورام 1 جم', 'Amoxicillin + Clavulanic Acid', 'Antibiotic', 'Tablets', '6221234005', 'B-03-Mid', 98.00, 78.40, 18, 8, true),
  ('11111111-1111-1111-1111-111111111106', 'Hibiotic 1g', 'هاي بيوتك 1 جم أقراص', 'Amoxicillin + Clavulanic Acid', 'Antibiotic', 'Tablets', '6221234006', 'B-03-Bottom', 90.00, 72.00, 4, 10, true), -- Low stock!
  ('11111111-1111-1111-1111-111111111107', 'Cataflam 50mg', 'كتافلام 50 مجم أقراص', 'Diclofenac Potassium', 'Anti-inflammatory', 'Tablets', '6221234007', 'A-05-Top', 62.00, 49.60, 85, 15, false),
  ('11111111-1111-1111-1111-111111111108', 'Voltaren 100mg SR', 'فولتارين 100 مجم ممتد المفعول', 'Diclofenac Sodium', 'Anti-inflammatory', 'Tablets', '6221234008', 'A-05-Mid', 75.00, 60.00, 32, 10, false),
  ('11111111-1111-1111-1111-111111111109', 'Concor 5mg Plus', 'كونكور 5 بلس', 'Bisoprolol + Hydrochlorothiazide', 'Cardiovascular', 'Tablets', '6221234009', 'C-02-Chronic', 80.00, 64.00, 60, 15, true),
  ('11111111-1111-1111-1111-111111111110', 'Bisocard 5mg Plus', 'بيسوكارد 5 بلس', 'Bisoprolol + Hydrochlorothiazide', 'Cardiovascular', 'Tablets', '6221234010', 'C-02-Chronic', 48.00, 38.40, 25, 10, true),
  ('11111111-1111-1111-1111-111111111111', 'Otrivin Adult 0.1% Drops', 'أوتريفين نقط أنف للكبار', 'Xylometazoline HCl', 'ENT / Cold', 'Drops', '6221234011', 'D-01-Drops', 22.00, 17.60, 50, 10, false),
  ('11111111-1111-1111-1111-111111111112', 'Xylo-Acino 0.1%', 'زيلو أكينو نقط أنف', 'Xylometazoline HCl', 'ENT / Cold', 'Drops', '6221234012', 'D-01-Drops', 15.00, 12.00, 3, 10, false), -- Low stock!
  ('11111111-1111-1111-1111-111111111113', 'Glaritus Insulin 100 IU', 'جلاريتوس أنسولين قلم', 'Insulin Glargine', 'Diabetes', 'Injection', '6221234013', 'Fridge-Door', 210.00, 175.00, 14, 5, true),
  ('11111111-1111-1111-1111-111111111114', 'Lantus SoloStar 100 IU', 'لانتوس سولوستار أقلام', 'Insulin Glargine', 'Diabetes', 'Injection', '6221234014', 'Fridge-Shelf1', 340.00, 285.00, 8, 4, true)
on conflict (id) do nothing;

-- Seed Substitutes / Alternatives (المثائل والبدائل)
insert into public.medicine_substitutes (medicine_id, substitute_medicine_id, relation_type, notes)
values
  ('11111111-1111-1111-1111-111111111101', '11111111-1111-1111-1111-111111111102', 'identical', 'Same composition (Paracetamol 500mg + Caffeine 65mg), Egyptian manufacturer'),
  ('11111111-1111-1111-1111-111111111101', '11111111-1111-1111-1111-111111111103', 'identical', 'Exact generic substitute'),
  ('11111111-1111-1111-1111-111111111104', '11111111-1111-1111-1111-111111111105', 'identical', 'Identical formula and bioequivalence'),
  ('11111111-1111-1111-1111-111111111104', '11111111-1111-1111-1111-111111111106', 'identical', 'Lower price generic alternative'),
  ('11111111-1111-1111-1111-111111111109', '11111111-1111-1111-1111-111111111110', 'identical', 'Same strength and active ingredients'),
  ('11111111-1111-1111-1111-111111111111', '11111111-1111-1111-1111-111111111112', 'identical', 'Xylometazoline 0.1% equivalent')
on conflict do nothing;

-- Seed Suppliers
insert into public.suppliers (name, phone, rep_name, rep_phone, balance_due)
values
  ('Ibnsina Pharma (ابن سينا فارما)', '0224156000', 'Mohamed Tarek (ك/ محمد طارق)', '01012345678', 14500.00),
  ('United Pharmacists (المتحدة للصيادلة)', '0227921100', 'Ahmed Sayed (ك/ أحمد سيد)', '01123456789', 8200.00),
  ('Pharma Overseas (فارما أوفرسيز)', '0224018888', 'Hossam Ali (ك/ حسام علي)', '01234567890', 3150.00)
on conflict do nothing;
