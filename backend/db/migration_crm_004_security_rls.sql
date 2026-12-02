-- =====================================================================
-- migration_crm_004_security_rls.sql — เปิดตัวกันการเข้าถึงจากภายนอก (Row Level Security)
-- รันเป็นตัวสุดท้าย · รันซ้ำได้
--
-- ทำไม: Supabase ให้สิทธิ์ role "anon" กับทุกตารางใน public โดยปริยาย ตารางที่ไม่เปิด RLS
--       จะอ่าน/เขียนได้ผ่าน REST API ของ Supabase ด้วย anon key โดยไม่ผ่าน server ของร้าน
--       เปิด RLS โดยไม่ใส่ policy = ปิดทางนั้นทั้งหมด
-- ไม่กระทบ server ของร้าน: ต่อฐานข้อมูลด้วย role postgres (เจ้าของตาราง + BYPASSRLS)
--       เหมือนอีก 13 ตารางเดิมที่เปิด RLS ไว้อยู่แล้วและใช้งานได้ปกติ
-- ครอบคลุม: ตาราง crm_* ทั้งหมด · ตารางมินิเกม 4 ตาราง ·
--           5 ตารางเดิมที่ยังไม่ได้เปิด (พี่อนุมัติ 2 ธ.ค. 2569)
-- ย้อนกลับ (เฉพาะ 5 ตารางเดิม): ALTER TABLE <ชื่อ> DISABLE ROW LEVEL SECURITY;
-- =====================================================================
BEGIN;

DO $$
DECLARE r RECORD;
BEGIN
  FOR r IN
    SELECT c.relname
      FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
     WHERE n.nspname = 'public' AND c.relkind = 'r' AND NOT c.relrowsecurity
       AND (c.relname LIKE 'crm\_%'
            OR c.relname IN ('game_players', 'game_sessions', 'rewards', 'point_transactions',
                             'receipts', 'payments', 'work_orders', 'work_order_items', 'schema_migrations'))
  LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', r.relname);
  END LOOP;
END $$;

COMMIT;
