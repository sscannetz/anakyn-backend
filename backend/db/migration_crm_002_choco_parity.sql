-- =====================================================================
-- Anakyn CRM — migration 002 : ทำให้กติกาเหมือน ChocoCRM (พี่สั่ง 1 ธ.ค. 2569)
-- ต้องรันหลัง migration_crm_001_core.sql · รันซ้ำได้ (idempotent)
--
-- สิ่งที่เพิ่ม
--   A. กติกาแต้ม    : 1,000 บาท = 1 แต้ม แบบ "ไม่ทบยอด" · แต้มไม่หมดอายุ (เหมือน Choco)
--   B. ระดับสมาชิก  : ขึ้นระดับ / รักษาระดับ / ลดระดับ ตามยอดใช้จ่ายสะสมในช่วงวัน + อายุระดับ + สิทธิ์ที่แจกเมื่อขึ้นระดับ
--   C. สิทธิพิเศษ   : จำกัดการซื้อและการใช้ (รวม/ปี/เดือน/วัน และต่อคน) · 1 สิทธิ์ใช้ได้หลายครั้ง (เช่น x3)
--   D. แต้มต้อนรับ  : สมัครใหม่ได้แต้ม (Welcome 10 Point)
--   E. แพ็กเกจ      : เปิดแพ็กเกจ → ได้สิทธิ์ตามรายการ (Service 3 ครั้ง)
--   F. PDPA         : ช่องข้อมูลแบบฟอร์มเพิ่ม (หัวข้อ, บริษัท, ติดต่อ, เวลาทำการ, ช่องทาง)
--   G. QR Code      : พนักงานสร้าง QR สะสมแต้ม / แต้มพิเศษ ให้ลูกค้าสแกนรับเอง + เทมเพลต
--
-- ข้อสมมติที่น้องตั้งเอง (Choco ไม่ได้บอกชัด — แก้ได้ภายหลัง)
--   • "ยอดสะสมภายใน N วัน" ของการขึ้นระดับ นับเฉพาะยอดหลังจากเข้าระดับปัจจุบัน (กันกระโดดหลายขั้นในบิลเดียว)
--   • จำกัดสิทธิ์ต่อปี/เดือน/วัน นับตามปฏิทิน เวลาไทย
--   • จำนวนสิทธิ์ 999 = ไม่จำกัดจำนวนครั้ง
-- =====================================================================
BEGIN;

-- ---------------------------------------------------------------------
-- A) กติกาแต้ม → ไม่ทบยอด
-- ---------------------------------------------------------------------
ALTER TABLE crm_point_rules ALTER COLUMN carry_remainder SET DEFAULT FALSE;
UPDATE crm_point_rules SET carry_remainder = FALSE, name = '1000 บาท = 1 แต้ม'
 WHERE name = '1,000 บาท = 1 แต้ม (เศษทบบิลถัดไป)';

-- ---------------------------------------------------------------------
-- B) ระดับสมาชิก
-- ---------------------------------------------------------------------
ALTER TABLE crm_tiers
  ADD COLUMN IF NOT EXISTS detail           TEXT,
  ADD COLUMN IF NOT EXISTS icon_url         TEXT,
  ADD COLUMN IF NOT EXISTS card_image_url   TEXT,
  ADD COLUMN IF NOT EXISTS valid_days       INTEGER,          -- อายุระดับ (วัน) NULL = ไม่หมดอายุ
  ADD COLUMN IF NOT EXISTS up_spend         NUMERIC(14,2),    -- ยอดสะสมที่ทำให้ขึ้นระดับถัดไป NULL = ไม่มีระดับถัดไป
  ADD COLUMN IF NOT EXISTS up_window_days   INTEGER,          -- นับยอดย้อนหลังกี่วัน NULL = นับทั้งหมด
  ADD COLUMN IF NOT EXISTS keep_spend       NUMERIC(14,2),    -- ยอดขั้นต่ำเพื่อรักษาระดับเมื่อครบอายุ NULL = ไม่ต้องรักษา
  ADD COLUMN IF NOT EXISTS keep_window_days INTEGER,
  ADD COLUMN IF NOT EXISTS keep_max_times   INTEGER,          -- รักษาระดับได้กี่ครั้ง NULL = ไม่จำกัด
  ADD COLUMN IF NOT EXISTS down_to_level    SMALLINT;         -- รักษาไม่ได้ → ลดไประดับไหน

ALTER TABLE customers
  ADD COLUMN IF NOT EXISTS crm_tier_since      TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS crm_tier_expires_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS crm_tier_keep_count INTEGER NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS crm_tier_ledger_mark BIGINT NOT NULL DEFAULT 0;   -- เลขแถวสมุดบัญชีล่าสุดตอนเข้าระดับ (ยอดขึ้นระดับนับเฉพาะแถวหลังจากนี้)

-- สิทธิ์ที่แจกอัตโนมัติเมื่อ "ขึ้นมาถึง" ระดับนี้
CREATE TABLE IF NOT EXISTS crm_tier_rewards (
  id         BIGSERIAL PRIMARY KEY,
  tier_id    SMALLINT NOT NULL REFERENCES crm_tiers(id) ON DELETE CASCADE,
  reward_id  BIGINT   NOT NULL REFERENCES crm_rewards(id) ON DELETE CASCADE,
  qty        INTEGER  NOT NULL DEFAULT 1 CHECK (qty > 0),   -- 999 = ไม่จำกัด
  valid_days INTEGER  DEFAULT 365,                          -- อายุสิทธิ์ที่แจก NULL = ไม่หมดอายุ
  UNIQUE (tier_id, reward_id)
);

-- ---------------------------------------------------------------------
-- C) สิทธิพิเศษ — จำกัดการซื้อ/การใช้แบบ Choco
-- ---------------------------------------------------------------------
ALTER TABLE crm_rewards
  ADD COLUMN IF NOT EXISTS detail_en          TEXT,
  ADD COLUMN IF NOT EXISTS face_value         NUMERIC(12,2),  -- มูลค่าคูปอง/ของรางวัล
  ADD COLUMN IF NOT EXISTS buy_limit_total    INTEGER,        -- จำกัดการซื้อ (แลกรับ) ทั้งหมด
  ADD COLUMN IF NOT EXISTS buy_limit_year     INTEGER,
  ADD COLUMN IF NOT EXISTS buy_limit_month    INTEGER,
  ADD COLUMN IF NOT EXISTS buy_limit_day      INTEGER,
  ADD COLUMN IF NOT EXISTS buy_member_year    INTEGER,        -- ต่อคน (ต่อคนทั้งหมด = per_member_limit เดิม)
  ADD COLUMN IF NOT EXISTS buy_member_month   INTEGER,
  ADD COLUMN IF NOT EXISTS buy_member_day     INTEGER,
  ADD COLUMN IF NOT EXISTS use_starts_at      TIMESTAMPTZ,    -- ช่วงเวลาใช้สิทธิ์ NULL = ใช้ได้เลย
  ADD COLUMN IF NOT EXISTS use_ends_at        TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS use_limit_total    INTEGER,
  ADD COLUMN IF NOT EXISTS use_limit_year     INTEGER,
  ADD COLUMN IF NOT EXISTS use_limit_month    INTEGER,
  ADD COLUMN IF NOT EXISTS use_limit_day      INTEGER,
  ADD COLUMN IF NOT EXISTS use_member_total   INTEGER,
  ADD COLUMN IF NOT EXISTS use_member_year    INTEGER,
  ADD COLUMN IF NOT EXISTS use_member_month   INTEGER,
  ADD COLUMN IF NOT EXISTS use_member_day     INTEGER;

-- 1 สิทธิ์ใช้ได้หลายครั้ง (คงเหลือ 3 สิทธิ์) + ที่มาของสิทธิ์
ALTER TABLE crm_redemptions
  ADD COLUMN IF NOT EXISTS qty_total         INTEGER NOT NULL DEFAULT 1 CHECK (qty_total > 0),
  ADD COLUMN IF NOT EXISTS qty_used          INTEGER NOT NULL DEFAULT 0 CHECK (qty_used >= 0),
  ADD COLUMN IF NOT EXISTS source            TEXT NOT NULL DEFAULT 'redeem',   -- redeem / tier / package
  ADD COLUMN IF NOT EXISTS member_package_id BIGINT;
DO $$ BEGIN
  ALTER TABLE crm_redemptions ADD CONSTRAINT chk_crm_red_qty CHECK (qty_used <= qty_total);
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN
  ALTER TABLE crm_redemptions ADD CONSTRAINT chk_crm_red_source CHECK (source IN ('redeem','tier','package'));
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

-- บันทึกการใช้สิทธิ์ทุกครั้ง (ใช้นับ "ใช้ได้ 2 สิทธิ์ต่อคนต่อปี")
CREATE TABLE IF NOT EXISTS crm_redemption_uses (
  id            BIGSERIAL PRIMARY KEY,
  redemption_id BIGINT NOT NULL REFERENCES crm_redemptions(id),
  customer_id   UUID   NOT NULL REFERENCES customers(id),
  reward_id     BIGINT NOT NULL REFERENCES crm_rewards(id),
  sale_id       UUID REFERENCES sales(id),
  used_by       UUID REFERENCES users(id),
  used_at       TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_crm_uses_reward ON crm_redemption_uses (reward_id, used_at DESC);
CREATE INDEX IF NOT EXISTS idx_crm_uses_cust   ON crm_redemption_uses (customer_id, reward_id, used_at DESC);

-- ---------------------------------------------------------------------
-- D) กิจกรรมต้อนรับ
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS crm_welcome_rules (
  id         SERIAL PRIMARY KEY,
  name       TEXT NOT NULL,
  points     INTEGER NOT NULL CHECK (points > 0),
  starts_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  ends_at    TIMESTAMPTZ,
  is_active  BOOLEAN NOT NULL DEFAULT TRUE,
  created_by UUID REFERENCES users(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------------
-- E) แพ็กเกจ
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS crm_packages (
  id          BIGSERIAL PRIMARY KEY,
  name_th     TEXT NOT NULL,
  name_en     TEXT,
  detail      TEXT,
  image_url   TEXT,
  points_cost INTEGER NOT NULL DEFAULT 0 CHECK (points_cost >= 0),   -- 0 = แพ็กเกจฟรี
  price_baht  NUMERIC(12,2),                                         -- ราคาขาย (บันทึกไว้เฉย ๆ การรับเงินทำที่ระบบขายเดิม)
  valid_days  INTEGER,                                               -- อายุหลังเปิด NULL = ไม่หมดอายุ
  open_limit_member INTEGER,                                         -- เปิดได้กี่ครั้งต่อคน NULL = ไม่จำกัด
  starts_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  ends_at     TIMESTAMPTZ,
  is_active   BOOLEAN NOT NULL DEFAULT TRUE,
  created_by  UUID REFERENCES users(id),
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS crm_package_items (
  id         BIGSERIAL PRIMARY KEY,
  package_id BIGINT NOT NULL REFERENCES crm_packages(id) ON DELETE CASCADE,
  reward_id  BIGINT NOT NULL REFERENCES crm_rewards(id),
  qty        INTEGER NOT NULL DEFAULT 1 CHECK (qty > 0),
  UNIQUE (package_id, reward_id)
);
CREATE TABLE IF NOT EXISTS crm_member_packages (
  id           BIGSERIAL PRIMARY KEY,
  customer_id  UUID   NOT NULL REFERENCES customers(id),
  package_id   BIGINT NOT NULL REFERENCES crm_packages(id),
  points_spent INTEGER NOT NULL DEFAULT 0,
  opened_by    UUID REFERENCES users(id),
  opened_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  expires_at   TIMESTAMPTZ
);
CREATE INDEX IF NOT EXISTS idx_crm_mpkg_customer ON crm_member_packages (customer_id, opened_at DESC);
DO $$ BEGIN
  ALTER TABLE crm_redemptions ADD CONSTRAINT fk_crm_red_mpkg FOREIGN KEY (member_package_id) REFERENCES crm_member_packages(id);
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

-- สมุดบัญชีแต้ม: เพิ่มประเภท 'package' (ใช้แต้มเปิดแพ็กเกจ) และ 'qr' ไม่ต้องมี (QR ลงเป็น earn/bonus)
ALTER TABLE crm_point_ledger DROP CONSTRAINT IF EXISTS crm_point_ledger_type_check;
ALTER TABLE crm_point_ledger ADD CONSTRAINT crm_point_ledger_type_check
  CHECK (type IN ('earn','bonus','welcome','game','redeem','package','refund','adjust','cancel','expire'));

-- ---------------------------------------------------------------------
-- F) PDPA — ช่องของแบบฟอร์มแบบ Choco
-- ---------------------------------------------------------------------
ALTER TABLE crm_consent_versions
  ADD COLUMN IF NOT EXISTS title          TEXT,
  ADD COLUMN IF NOT EXISTS company_name   TEXT,
  ADD COLUMN IF NOT EXISTS contact_phone  TEXT,
  ADD COLUMN IF NOT EXISTS contact_email  TEXT,
  ADD COLUMN IF NOT EXISTS business_hours TEXT,
  ADD COLUMN IF NOT EXISTS channels       TEXT[] NOT NULL DEFAULT '{}';   -- sms / email / line

-- ---------------------------------------------------------------------
-- G) QR Code สะสมแต้ม + เทมเพลต
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS crm_qr_templates (
  id          BIGSERIAL PRIMARY KEY,
  name        TEXT NOT NULL,
  kind        TEXT NOT NULL CHECK (kind IN ('earn','bonus')),
  amount_baht NUMERIC(14,2),
  points      INTEGER,
  note        TEXT,
  created_by  UUID REFERENCES users(id),
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS crm_qr_codes (
  id          BIGSERIAL PRIMARY KEY,
  code        TEXT NOT NULL UNIQUE,
  kind        TEXT NOT NULL CHECK (kind IN ('earn','bonus')),   -- earn = จากยอดใช้จ่าย · bonus = แต้มพิเศษ
  amount_baht NUMERIC(14,2),
  points      INTEGER,
  receipt_ref TEXT,
  note        TEXT,
  expires_at  TIMESTAMPTZ NOT NULL,
  status      TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open','claimed','cancelled')),
  claimed_by  UUID REFERENCES customers(id),
  claimed_at  TIMESTAMPTZ,
  ledger_id   BIGINT REFERENCES crm_point_ledger(id),
  created_by  UUID REFERENCES users(id),
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT chk_crm_qr_value CHECK ((kind = 'earn' AND amount_baht > 0) OR (kind = 'bonus' AND points > 0))
);
CREATE INDEX IF NOT EXISTS idx_crm_qr_created ON crm_qr_codes (created_at DESC);

CREATE TABLE IF NOT EXISTS crm_settings (
  key        TEXT PRIMARY KEY,
  value      JSONB NOT NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- =====================================================================
-- ฟังก์ชัน
-- =====================================================================

-- ยอดใช้จ่ายสุทธิของสมาชิก นับเฉพาะแถวหลัง p_mark และตั้งแต่เวลา p_from (แถว cancel มียอดติดลบ จึงหักออกเอง)
CREATE OR REPLACE FUNCTION crm_spend_since(p_customer UUID, p_mark BIGINT, p_from TIMESTAMPTZ) RETURNS NUMERIC
LANGUAGE sql STABLE AS $$
  SELECT COALESCE(sum(amount_baht), 0) FROM crm_point_ledger
   WHERE customer_id = p_customer AND type IN ('earn','cancel') AND amount_baht IS NOT NULL
     AND id > COALESCE(p_mark, 0) AND (p_from IS NULL OR created_at >= p_from);
$$;

-- ย้ายสมาชิกไประดับใหม่ + ลงประวัติ + (ถ้าเป็นการขึ้นระดับ) แจกสิทธิ์ของระดับนั้น
CREATE OR REPLACE FUNCTION crm_set_tier(p_customer UUID, p_tier SMALLINT, p_reason TEXT, p_grant BOOLEAN DEFAULT FALSE) RETURNS VOID
LANGUAGE plpgsql AS $$
DECLARE v_old SMALLINT; t crm_tiers%ROWTYPE; g RECORD; v_code TEXT;
BEGIN
  SELECT crm_tier_id INTO v_old FROM customers WHERE id = p_customer;
  SELECT * INTO t FROM crm_tiers WHERE id = p_tier;
  -- จำเลขแถวสมุดบัญชีล่าสุดไว้ — บิลที่ทำให้ขึ้นระดับจะไม่ถูกนับซ้ำในขั้นถัดไป
  UPDATE customers SET crm_tier_id = t.id, crm_tier_since = now(), crm_tier_keep_count = 0,
         crm_tier_ledger_mark = COALESCE((SELECT max(id) FROM crm_point_ledger WHERE customer_id = p_customer), 0),
         crm_tier_expires_at = CASE WHEN t.valid_days IS NULL THEN NULL ELSE now() + make_interval(days => t.valid_days) END
   WHERE id = p_customer;
  INSERT INTO crm_tier_history (customer_id, from_tier_id, to_tier_id, reason) VALUES (p_customer, v_old, t.id, p_reason);
  IF p_grant THEN
    FOR g IN SELECT tr.*, w.name_th FROM crm_tier_rewards tr JOIN crm_rewards w ON w.id = tr.reward_id AND w.is_active WHERE tr.tier_id = t.id LOOP
      v_code := 'AKG-' || upper(substr(md5(random()::text || clock_timestamp()::text), 1, 4)) || '-' || upper(substr(md5(random()::text), 1, 4));
      INSERT INTO crm_redemptions (customer_id, reward_id, code, points_spent, channel, qty_total, source, expires_at)
      VALUES (p_customer, g.reward_id, v_code, 0, 'auto', g.qty, 'tier',
              CASE WHEN g.valid_days IS NULL THEN NULL ELSE now() + make_interval(days => g.valid_days) END);
    END LOOP;
  END IF;
END $$;

-- ตรวจระดับของสมาชิก 1 คน : (1) ครบอายุระดับ → รักษา หรือ ลดระดับ  (2) ยอดถึงเกณฑ์ → ขึ้นระดับถัดไป
-- แทนฟังก์ชันเดิมใน 001 (ชื่อเดิม เรียกจากที่เดิมได้เลย)
CREATE OR REPLACE FUNCTION crm_refresh_tier(p_customer UUID) RETURNS SMALLINT
LANGUAGE plpgsql AS $$
DECLARE c customers%ROWTYPE; t crm_tiers%ROWTYPE; n crm_tiers%ROWTYPE; v_spend NUMERIC; v_from TIMESTAMPTZ; i INT := 0;
BEGIN
  SELECT * INTO c FROM customers WHERE id = p_customer;
  IF NOT FOUND OR NOT c.is_member THEN RETURN NULL; END IF;
  IF c.crm_tier_id IS NULL THEN
    SELECT * INTO t FROM crm_tiers WHERE is_active ORDER BY level LIMIT 1;
    IF NOT FOUND THEN RETURN NULL; END IF;
    PERFORM crm_set_tier(p_customer, t.id, 'สมัครสมาชิก', FALSE);
    SELECT * INTO c FROM customers WHERE id = p_customer;
  END IF;

  LOOP
    i := i + 1; EXIT WHEN i > 10;
    SELECT * INTO t FROM crm_tiers WHERE id = c.crm_tier_id;
    -- (1) ครบอายุระดับ
    IF c.crm_tier_expires_at IS NOT NULL AND c.crm_tier_expires_at <= now() THEN
      v_from := CASE WHEN t.keep_window_days IS NULL THEN NULL ELSE c.crm_tier_expires_at - make_interval(days => t.keep_window_days) END;
      SELECT COALESCE(sum(amount_baht), 0) INTO v_spend FROM crm_point_ledger
       WHERE customer_id = p_customer AND type IN ('earn','cancel') AND amount_baht IS NOT NULL
         AND (v_from IS NULL OR created_at >= v_from) AND created_at <= c.crm_tier_expires_at;
      IF t.keep_spend IS NOT NULL AND v_spend >= t.keep_spend
         AND (t.keep_max_times IS NULL OR c.crm_tier_keep_count < t.keep_max_times) THEN
        UPDATE customers SET crm_tier_keep_count = crm_tier_keep_count + 1,
               crm_tier_expires_at = crm_tier_expires_at + make_interval(days => COALESCE(t.valid_days, 365)) WHERE id = p_customer;
        INSERT INTO crm_tier_history (customer_id, from_tier_id, to_tier_id, reason) VALUES (p_customer, t.id, t.id, 'รักษาระดับ');
      ELSE
        SELECT * INTO n FROM crm_tiers WHERE level = t.down_to_level AND is_active;
        IF NOT FOUND THEN
          UPDATE customers SET crm_tier_expires_at = NULL WHERE id = p_customer;   -- ไม่มีระดับให้ลด → อยู่ระดับเดิมต่อ
        ELSE
          PERFORM crm_set_tier(p_customer, n.id, 'ลดระดับ (ยอดไม่ถึงเกณฑ์รักษาระดับ)', FALSE);
        END IF;
      END IF;
      SELECT * INTO c FROM customers WHERE id = p_customer;
      CONTINUE;
    END IF;
    -- (2) ขึ้นระดับถัดไป (ทีละ 1 ขั้นต่อการตรวจ 1 รอบ — ยอดนับใหม่หลังเข้าระดับ)
    IF t.up_spend IS NOT NULL THEN
      SELECT * INTO n FROM crm_tiers WHERE level > t.level AND is_active ORDER BY level LIMIT 1;
      IF FOUND THEN
        v_from := CASE WHEN t.up_window_days IS NULL THEN NULL ELSE now() - make_interval(days => t.up_window_days) END;
        IF crm_spend_since(p_customer, c.crm_tier_ledger_mark, v_from) >= t.up_spend THEN
          PERFORM crm_set_tier(p_customer, n.id, 'ยอดใช้จ่ายสะสมถึงเกณฑ์', TRUE);
        END IF;
      END IF;
    END IF;
    EXIT;
  END LOOP;
  RETURN (SELECT crm_tier_id FROM customers WHERE id = p_customer);
END $$;

-- ตรวจระดับของทุกคนที่ครบอายุแล้ว (ให้ backend เรียกวันละครั้ง) — คืนจำนวนคนที่ถูกตรวจ
CREATE OR REPLACE FUNCTION crm_run_tier_maintenance() RETURNS INTEGER
LANGUAGE plpgsql AS $$
DECLARE r RECORD; n INTEGER := 0;
BEGIN
  FOR r IN SELECT id FROM customers WHERE is_member AND crm_tier_expires_at IS NOT NULL AND crm_tier_expires_at <= now() FOR UPDATE LOOP
    PERFORM crm_refresh_tier(r.id); n := n + 1;
  END LOOP;
  RETURN n;
END $$;

-- สมัครสมาชิก — เพิ่มแต้มต้อนรับ (ให้ครั้งเดียวตอนเป็นสมาชิกครั้งแรก)
CREATE OR REPLACE FUNCTION crm_register_member(p_phone TEXT, p_full_name TEXT, p_user UUID, p_customer UUID DEFAULT NULL) RETURNS UUID
LANGUAGE plpgsql AS $$
DECLARE v_id UUID; v_was BOOLEAN := FALSE; w crm_welcome_rules%ROWTYPE;
BEGIN
  IF p_phone IS NULL OR btrim(p_phone) = '' THEN RAISE EXCEPTION 'ต้องระบุเบอร์โทร' USING ERRCODE = 'P0001'; END IF;
  IF EXISTS (SELECT 1 FROM customers WHERE is_member AND phone = p_phone AND id IS DISTINCT FROM p_customer) THEN
    RAISE EXCEPTION 'เบอร์โทรนี้เป็นสมาชิกอยู่แล้ว' USING ERRCODE = 'P0001';
  END IF;
  IF p_customer IS NULL THEN
    INSERT INTO customers (full_name, phone) VALUES (p_full_name, p_phone) RETURNING id INTO v_id;
  ELSE
    v_id := p_customer;
    SELECT is_member INTO v_was FROM customers WHERE id = v_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'ไม่พบลูกค้า' USING ERRCODE = 'P0001'; END IF;
    UPDATE customers SET full_name = COALESCE(p_full_name, full_name), phone = p_phone WHERE id = v_id;
  END IF;
  UPDATE customers SET is_member = TRUE, member_since = COALESCE(member_since, now()),
         member_code = COALESCE(member_code, 'AK-' || lpad(nextval('crm_member_code_seq')::text, 4, '0'))
   WHERE id = v_id;
  PERFORM crm_refresh_tier(v_id);
  INSERT INTO crm_audit_log (user_id, action, entity, entity_id) VALUES (p_user, 'member.register', 'customer', v_id::text);
  IF NOT COALESCE(v_was, FALSE) AND NOT EXISTS (SELECT 1 FROM crm_point_ledger WHERE customer_id = v_id AND type = 'welcome') THEN
    SELECT * INTO w FROM crm_welcome_rules WHERE is_active AND starts_at <= now() AND (ends_at IS NULL OR ends_at > now())
     ORDER BY starts_at DESC LIMIT 1;
    IF FOUND THEN
      INSERT INTO crm_point_ledger (customer_id, type, points, reason, created_by) VALUES (v_id, 'welcome', w.points, w.name, p_user);
      UPDATE customers SET crm_points_earned = crm_points_earned + w.points WHERE id = v_id;
    END IF;
  END IF;
  RETURN v_id;
END $$;

-- ช่วงเวลาปฏิทิน (เวลาไทย) ของ ปี / เดือน / วัน ปัจจุบัน
CREATE OR REPLACE FUNCTION crm_period_start(p_unit TEXT) RETURNS TIMESTAMPTZ
LANGUAGE sql STABLE AS $$
  SELECT date_trunc(p_unit, now() AT TIME ZONE 'Asia/Bangkok') AT TIME ZONE 'Asia/Bangkok';
$$;

-- ตรวจเพดาน : โยน error ถ้าเกิน (p_what = 'buy' นับจากสิทธิ์ที่แลก · 'use' นับจากการใช้จริง)
CREATE OR REPLACE FUNCTION crm_check_reward_limits(p_what TEXT, p_reward BIGINT, p_customer UUID) RETURNS VOID
LANGUAGE plpgsql AS $$
DECLARE w crm_rewards%ROWTYPE; lim INTEGER; cnt INTEGER; u TEXT; scope TEXT; v_from TIMESTAMPTZ; label TEXT;
BEGIN
  SELECT * INTO w FROM crm_rewards WHERE id = p_reward;
  FOREACH scope IN ARRAY ARRAY['all','member'] LOOP
    FOREACH u IN ARRAY ARRAY['total','year','month','day'] LOOP
      lim := CASE p_what || ':' || scope || ':' || u
        WHEN 'buy:all:total'    THEN w.buy_limit_total   WHEN 'buy:all:year'    THEN w.buy_limit_year
        WHEN 'buy:all:month'    THEN w.buy_limit_month   WHEN 'buy:all:day'     THEN w.buy_limit_day
        WHEN 'buy:member:total' THEN w.per_member_limit  WHEN 'buy:member:year' THEN w.buy_member_year
        WHEN 'buy:member:month' THEN w.buy_member_month  WHEN 'buy:member:day'  THEN w.buy_member_day
        WHEN 'use:all:total'    THEN w.use_limit_total   WHEN 'use:all:year'    THEN w.use_limit_year
        WHEN 'use:all:month'    THEN w.use_limit_month   WHEN 'use:all:day'     THEN w.use_limit_day
        WHEN 'use:member:total' THEN w.use_member_total  WHEN 'use:member:year' THEN w.use_member_year
        WHEN 'use:member:month' THEN w.use_member_month  WHEN 'use:member:day'  THEN w.use_member_day END;
      CONTINUE WHEN lim IS NULL;
      v_from := CASE WHEN u = 'total' THEN NULL ELSE crm_period_start(u) END;
      IF p_what = 'buy' THEN
        SELECT count(*) INTO cnt FROM crm_redemptions
         WHERE reward_id = p_reward AND source = 'redeem' AND status IN ('issued','used','expired')
           AND (scope = 'all' OR customer_id = p_customer) AND (v_from IS NULL OR issued_at >= v_from);
      ELSE
        SELECT count(*) INTO cnt FROM crm_redemption_uses
         WHERE reward_id = p_reward AND (scope = 'all' OR customer_id = p_customer) AND (v_from IS NULL OR used_at >= v_from);
      END IF;
      IF cnt >= lim THEN
        label := (CASE WHEN p_what = 'buy' THEN 'แลกรับ' ELSE 'ใช้' END) || 'สิทธิ์นี้ครบ ' || lim || ' สิทธิ์'
              || (CASE WHEN scope = 'member' THEN 'ต่อคน' ELSE '' END)
              || (CASE u WHEN 'year' THEN 'ต่อปี' WHEN 'month' THEN 'ต่อเดือน' WHEN 'day' THEN 'ต่อวัน' ELSE '' END) || 'แล้ว';
        RAISE EXCEPTION '%', label USING ERRCODE = 'P0001';
      END IF;
    END LOOP;
  END LOOP;
END $$;

-- แลกรับสิทธิ์ — เหมือน 001 แต่ตรวจเพดานการซื้อแบบ Choco
CREATE OR REPLACE FUNCTION crm_issue_reward(p_customer UUID, p_reward BIGINT, p_user UUID DEFAULT NULL, p_channel TEXT DEFAULT 'staff')
RETURNS crm_redemptions LANGUAGE plpgsql AS $$
DECLARE c customers%ROWTYPE; w crm_rewards%ROWTYPE; v_level SMALLINT; v_red crm_redemptions; v_code TEXT;
BEGIN
  SELECT * INTO c FROM customers WHERE id = p_customer FOR UPDATE;
  IF NOT FOUND OR NOT c.is_member OR c.member_status <> 'active' THEN RAISE EXCEPTION 'ไม่พบสมาชิก หรือสมาชิกถูกระงับ' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO w FROM crm_rewards WHERE id = p_reward FOR UPDATE;
  IF NOT FOUND OR NOT w.is_active OR w.starts_at > now() OR (w.ends_at IS NOT NULL AND w.ends_at <= now()) THEN
    RAISE EXCEPTION 'สิทธิพิเศษนี้ยังไม่เปิดหรือหมดเขตแล้ว' USING ERRCODE = 'P0001';
  END IF;
  IF (p_channel = 'staff' AND NOT w.staff_can_issue) OR (p_channel = 'member' AND NOT w.member_can_issue) THEN
    RAISE EXCEPTION 'ช่องทางนี้แลกสิทธิ์นี้ไม่ได้' USING ERRCODE = 'P0001';
  END IF;
  SELECT COALESCE(level, 1) INTO v_level FROM crm_tiers WHERE id = c.crm_tier_id;
  IF COALESCE(v_level, 1) < w.min_tier_level THEN RAISE EXCEPTION 'ระดับสมาชิกไม่ถึง' USING ERRCODE = 'P0001'; END IF;
  IF w.stock_left IS NOT NULL AND w.stock_left <= 0 THEN RAISE EXCEPTION 'สิทธิ์หมดแล้ว' USING ERRCODE = 'P0001'; END IF;
  PERFORM crm_check_reward_limits('buy', p_reward, p_customer);
  IF c.crm_points_earned - c.crm_points_used < w.points_cost THEN
    RAISE EXCEPTION 'แต้มไม่พอ ขาดอีก % แต้ม', w.points_cost - (c.crm_points_earned - c.crm_points_used) USING ERRCODE = 'P0001';
  END IF;

  v_code := 'AKG-' || upper(substr(md5(random()::text || clock_timestamp()::text), 1, 4)) || '-' || upper(substr(md5(random()::text), 1, 4));
  INSERT INTO crm_redemptions (customer_id, reward_id, code, points_spent, channel, issued_by, expires_at)
  VALUES (p_customer, p_reward, v_code, w.points_cost, p_channel, p_user,
          CASE WHEN w.valid_days IS NULL THEN NULL ELSE now() + make_interval(days => w.valid_days) END)
  RETURNING * INTO v_red;
  IF w.stock_left IS NOT NULL THEN UPDATE crm_rewards SET stock_left = stock_left - 1 WHERE id = p_reward; END IF;
  IF w.points_cost > 0 THEN
    INSERT INTO crm_point_ledger (customer_id, type, points, redemption_id, reason, created_by)
    VALUES (p_customer, 'redeem', -w.points_cost, v_red.id, w.name_th, p_user);
    UPDATE customers SET crm_points_used = crm_points_used + w.points_cost WHERE id = p_customer;
  END IF;
  INSERT INTO crm_audit_log (user_id, action, entity, entity_id, detail)
  VALUES (p_user, 'reward.issue', 'redemption', v_red.id::text, jsonb_build_object('reward', p_reward, 'points', w.points_cost));
  RETURN v_red;
END $$;

-- ใช้สิทธิ์ 1 ครั้ง — รองรับสิทธิ์ที่ใช้ได้หลายครั้ง + เพดานการใช้ + ช่วงเวลาใช้
CREATE OR REPLACE FUNCTION crm_use_redemption(p_code TEXT, p_user UUID, p_sale UUID DEFAULT NULL)
RETURNS crm_redemptions LANGUAGE plpgsql AS $$
DECLARE v crm_redemptions; w crm_rewards%ROWTYPE;
BEGIN
  SELECT * INTO v FROM crm_redemptions WHERE code = p_code;
  IF NOT FOUND THEN RAISE EXCEPTION 'ไม่พบโค้ดนี้' USING ERRCODE = 'P0001'; END IF;
  PERFORM 1 FROM customers WHERE id = v.customer_id FOR UPDATE;        -- ล็อกลูกค้าก่อนเสมอ (ลำดับล็อกเดียวกับฟังก์ชันอื่น)
  SELECT * INTO w FROM crm_rewards WHERE id = v.reward_id FOR UPDATE;  -- กันนับเพดานรวมซ้อนกัน
  SELECT * INTO v FROM crm_redemptions WHERE id = v.id FOR UPDATE;
  IF v.status <> 'issued' THEN RAISE EXCEPTION 'โค้ดนี้ใช้ไม่ได้แล้ว (สถานะ %)', v.status USING ERRCODE = 'P0001'; END IF;
  IF v.expires_at IS NOT NULL AND v.expires_at <= now() THEN
    RAISE EXCEPTION 'โค้ดนี้หมดอายุแล้ว' USING ERRCODE = 'P0001';
  END IF;
  IF (w.use_starts_at IS NOT NULL AND w.use_starts_at > now()) OR (w.use_ends_at IS NOT NULL AND w.use_ends_at <= now()) THEN
    RAISE EXCEPTION 'ยังไม่อยู่ในช่วงเวลาที่ใช้สิทธิ์นี้ได้' USING ERRCODE = 'P0001';
  END IF;
  PERFORM crm_check_reward_limits('use', v.reward_id, v.customer_id);
  INSERT INTO crm_redemption_uses (redemption_id, customer_id, reward_id, sale_id, used_by) VALUES (v.id, v.customer_id, v.reward_id, p_sale, p_user);
  UPDATE crm_redemptions SET qty_used = qty_used + 1, used_by = p_user, used_at = now(), used_sale_id = COALESCE(p_sale, used_sale_id),
         status = CASE WHEN qty_total < 999 AND qty_used + 1 >= qty_total THEN 'used' ELSE 'issued' END
   WHERE id = v.id RETURNING * INTO v;
  INSERT INTO crm_audit_log (user_id, action, entity, entity_id) VALUES (p_user, 'reward.use', 'redemption', v.id::text);
  RETURN v;
END $$;

-- ยกเลิกสิทธิ์ — เหมือน 001 แต่ห้ามยกเลิกสิทธิ์ที่ใช้ไปบางส่วนแล้ว และสิทธิ์จากระดับ/แพ็กเกจไม่คืนสต็อก
CREATE OR REPLACE FUNCTION crm_cancel_redemption(p_id BIGINT, p_user UUID DEFAULT NULL)
RETURNS crm_redemptions LANGUAGE plpgsql AS $$
DECLARE v crm_redemptions;
BEGIN
  SELECT * INTO v FROM crm_redemptions WHERE id = p_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'ไม่พบรายการ' USING ERRCODE = 'P0001'; END IF;
  PERFORM 1 FROM customers WHERE id = v.customer_id FOR UPDATE;
  SELECT * INTO v FROM crm_redemptions WHERE id = p_id FOR UPDATE;
  IF v.status <> 'issued' OR v.qty_used > 0 THEN RAISE EXCEPTION 'ยกเลิกได้เฉพาะสิทธิ์ที่ยังไม่ได้ใช้' USING ERRCODE = 'P0001'; END IF;
  UPDATE crm_redemptions SET status = 'cancelled', cancelled_by = p_user, cancelled_at = now() WHERE id = p_id RETURNING * INTO v;
  IF v.source = 'redeem' THEN
    UPDATE crm_rewards SET stock_left = stock_left + 1 WHERE id = v.reward_id AND stock_left IS NOT NULL;
  END IF;
  IF v.points_spent > 0 THEN
    INSERT INTO crm_point_ledger (customer_id, type, points, redemption_id, reason, created_by)
    VALUES (v.customer_id, 'refund', v.points_spent, v.id, 'ยกเลิกสิทธิพิเศษ', p_user);
    UPDATE customers SET crm_points_used = crm_points_used - v.points_spent WHERE id = v.customer_id;
  END IF;
  INSERT INTO crm_audit_log (user_id, action, entity, entity_id) VALUES (p_user, 'reward.cancel', 'redemption', v.id::text);
  RETURN v;
END $$;

-- เปิดแพ็กเกจ — หักแต้ม (ถ้ามี) แล้วออกสิทธิ์ตามรายการในแพ็กเกจ
CREATE OR REPLACE FUNCTION crm_open_package(p_customer UUID, p_package BIGINT, p_user UUID DEFAULT NULL)
RETURNS crm_member_packages LANGUAGE plpgsql AS $$
DECLARE c customers%ROWTYPE; k crm_packages%ROWTYPE; m crm_member_packages; it RECORD; v_code TEXT; v_cnt INTEGER;
BEGIN
  SELECT * INTO c FROM customers WHERE id = p_customer FOR UPDATE;
  IF NOT FOUND OR NOT c.is_member OR c.member_status <> 'active' THEN RAISE EXCEPTION 'ไม่พบสมาชิก หรือสมาชิกถูกระงับ' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO k FROM crm_packages WHERE id = p_package;
  IF NOT FOUND OR NOT k.is_active OR k.starts_at > now() OR (k.ends_at IS NOT NULL AND k.ends_at <= now()) THEN
    RAISE EXCEPTION 'แพ็กเกจนี้ยังไม่เปิดหรือหมดเขตแล้ว' USING ERRCODE = 'P0001';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM crm_package_items WHERE package_id = p_package) THEN
    RAISE EXCEPTION 'แพ็กเกจนี้ยังไม่มีรายการสิทธิพิเศษ' USING ERRCODE = 'P0001';
  END IF;
  IF k.open_limit_member IS NOT NULL THEN
    SELECT count(*) INTO v_cnt FROM crm_member_packages WHERE customer_id = p_customer AND package_id = p_package;
    IF v_cnt >= k.open_limit_member THEN RAISE EXCEPTION 'เปิดแพ็กเกจนี้ครบจำนวนที่กำหนดแล้ว' USING ERRCODE = 'P0001'; END IF;
  END IF;
  IF c.crm_points_earned - c.crm_points_used < k.points_cost THEN
    RAISE EXCEPTION 'แต้มไม่พอ ขาดอีก % แต้ม', k.points_cost - (c.crm_points_earned - c.crm_points_used) USING ERRCODE = 'P0001';
  END IF;
  INSERT INTO crm_member_packages (customer_id, package_id, points_spent, opened_by, expires_at)
  VALUES (p_customer, p_package, k.points_cost, p_user,
          CASE WHEN k.valid_days IS NULL THEN NULL ELSE now() + make_interval(days => k.valid_days) END)
  RETURNING * INTO m;
  FOR it IN SELECT * FROM crm_package_items WHERE package_id = p_package LOOP
    v_code := 'AKG-' || upper(substr(md5(random()::text || clock_timestamp()::text), 1, 4)) || '-' || upper(substr(md5(random()::text), 1, 4));
    INSERT INTO crm_redemptions (customer_id, reward_id, code, points_spent, channel, issued_by, qty_total, source, member_package_id, expires_at)
    VALUES (p_customer, it.reward_id, v_code, 0, 'staff', p_user, it.qty, 'package', m.id, m.expires_at);
  END LOOP;
  IF k.points_cost > 0 THEN
    INSERT INTO crm_point_ledger (customer_id, type, points, reason, created_by) VALUES (p_customer, 'package', -k.points_cost, k.name_th, p_user);
    UPDATE customers SET crm_points_used = crm_points_used + k.points_cost WHERE id = p_customer;
  END IF;
  INSERT INTO crm_audit_log (user_id, action, entity, entity_id, detail)
  VALUES (p_user, 'package.open', 'member_package', m.id::text, jsonb_build_object('package', p_package, 'points', k.points_cost));
  RETURN m;
END $$;

-- สร้าง QR สะสมแต้ม (earn = ใส่ยอดเงิน · bonus = ใส่แต้มตรง ๆ)
CREATE OR REPLACE FUNCTION crm_create_qr(p_kind TEXT, p_amount NUMERIC, p_points INTEGER, p_receipt TEXT, p_note TEXT,
                                         p_expires TIMESTAMPTZ, p_user UUID) RETURNS crm_qr_codes
LANGUAGE plpgsql AS $$
DECLARE q crm_qr_codes; v_days INTEGER;
BEGIN
  IF p_kind NOT IN ('earn','bonus') THEN RAISE EXCEPTION 'ประเภท QR ไม่ถูกต้อง' USING ERRCODE = 'P0001'; END IF;
  IF p_kind = 'earn' AND (p_amount IS NULL OR p_amount <= 0) THEN RAISE EXCEPTION 'ยอดใช้จ่ายต้องมากกว่า 0' USING ERRCODE = 'P0001'; END IF;
  IF p_kind = 'bonus' AND (p_points IS NULL OR p_points <= 0) THEN RAISE EXCEPTION 'จำนวนแต้มต้องมากกว่า 0' USING ERRCODE = 'P0001'; END IF;
  SELECT COALESCE((value->>'expire_days')::int, 1) INTO v_days FROM crm_settings WHERE key = 'qr';
  IF p_expires IS NOT NULL AND p_expires <= now() THEN RAISE EXCEPTION 'วันหมดอายุ QR ต้องเป็นเวลาในอนาคต' USING ERRCODE = 'P0001'; END IF;
  INSERT INTO crm_qr_codes (code, kind, amount_baht, points, receipt_ref, note, expires_at, created_by)
  VALUES ('AKQ-' || upper(substr(md5(random()::text || clock_timestamp()::text), 1, 10)), p_kind,
          CASE WHEN p_kind = 'earn' THEN p_amount END, CASE WHEN p_kind = 'bonus' THEN p_points END,
          NULLIF(btrim(p_receipt), ''), NULLIF(btrim(p_note), ''),
          COALESCE(p_expires, now() + make_interval(days => COALESCE(v_days, 1))), p_user)
  RETURNING * INTO q;
  INSERT INTO crm_audit_log (user_id, action, entity, entity_id) VALUES (p_user, 'qr.create', 'qr', q.id::text);
  RETURN q;
END $$;

-- สมาชิกสแกน QR รับแต้ม (ใช้ได้ครั้งเดียว)
CREATE OR REPLACE FUNCTION crm_claim_qr(p_code TEXT, p_customer UUID) RETURNS crm_point_ledger
LANGUAGE plpgsql AS $$
DECLARE q crm_qr_codes; l crm_point_ledger;
BEGIN
  SELECT * INTO q FROM crm_qr_codes WHERE code = p_code FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'ไม่พบ QR นี้' USING ERRCODE = 'P0001'; END IF;
  IF q.status <> 'open' THEN RAISE EXCEPTION 'QR นี้ถูกใช้หรือถูกยกเลิกไปแล้ว' USING ERRCODE = 'P0001'; END IF;
  IF q.expires_at <= now() THEN RAISE EXCEPTION 'QR นี้หมดอายุแล้ว' USING ERRCODE = 'P0001'; END IF;
  IF q.kind = 'earn' THEN
    l := crm_earn_points(p_customer, q.amount_baht, q.created_by, NULL, q.receipt_ref, COALESCE(q.note, 'สแกน QR'));
  ELSE
    l := crm_adjust_points(p_customer, q.points, q.created_by, COALESCE(q.note, 'แต้มพิเศษจาก QR'), 'bonus');
  END IF;
  UPDATE crm_qr_codes SET status = 'claimed', claimed_by = p_customer, claimed_at = now(), ledger_id = l.id WHERE id = q.id;
  RETURN l;
END $$;

-- =====================================================================
-- ข้อมูลตั้งต้น — ลอกค่าจาก ChocoCRM ของร้าน (ดูเมื่อ 1 ธ.ค. 2569)
-- =====================================================================

-- ระดับสมาชิก : ตั้งค่าเฉพาะเมื่อยังไม่เคยตั้ง (up_spend ของระดับ 1 ยังว่าง)
UPDATE crm_tiers t SET
  name_th = v.name, name_en = v.name, valid_days = v.valid_days, up_spend = v.up_spend, up_window_days = v.up_win,
  keep_spend = v.keep_spend, keep_window_days = v.keep_win, down_to_level = v.down_to, card_color = v.color, is_active = TRUE
FROM (VALUES
  (1, 'ESSENCE',   NULL::int, 100000::numeric, 365,       NULL::numeric, NULL::int, NULL::int, 'Silver'),
  (2, 'SIGNATURE', 365,       100000,          365,       20000,         365,       1,         'Burgundy'),
  (3, 'PRESTIGE',  365,       100000,          365,       30000,         365,       2,         'Navy'),
  (4, 'LEGACY',    365,       NULL,            NULL::int, 30000,         365,       3,         'Black')
) AS v(level, name, valid_days, up_spend, up_win, keep_spend, keep_win, down_to, color)
WHERE t.level = v.level AND NOT EXISTS (SELECT 1 FROM crm_tiers WHERE up_spend IS NOT NULL OR keep_spend IS NOT NULL);

-- แต้มต้อนรับ
INSERT INTO crm_welcome_rules (name, points)
SELECT 'Welcome 10 Point', 10 WHERE NOT EXISTS (SELECT 1 FROM crm_welcome_rules);

-- สิทธิพิเศษ (คูปองแจกฟรีตามระดับ + service) — ใส่เฉพาะเมื่อยังไม่มีสิทธิพิเศษเลย
INSERT INTO crm_rewards (kind, name_th, name_en, points_cost, staff_can_issue, member_can_issue, use_member_year, sort_order)
SELECT 'coupon', v.name, v.name, 0, v.staff, FALSE, v.per_year, v.ord FROM (VALUES
  ('COMPLIMENTARY JEWELLERY SPA',              TRUE,  1,         1),
  ('JEWELLERY SPA + FITTING SERVICE',          FALSE, 2,         2),
  ('BIRTHDAY PRIVILEDGE',                      FALSE, 1,         3),
  ('PRIORITY SERVICE',                         FALSE, NULL::int, 4),
  ('PRIVATE EVENT INVITATION',                 FALSE, NULL,      5),
  ('PERSONAL JEWELLERY ADVISOR',               FALSE, NULL,      6),
  ('FAMILY CIRCLE BENEFITS',                   FALSE, NULL,      7),
  ('BIRTHDAY / NEW YEAR & X''MAS PRIVILEDGE',  FALSE, 1,         8),
  ('service',                                  FALSE, NULL,      9)
) AS v(name, staff, per_year, ord)
WHERE NOT EXISTS (SELECT 1 FROM crm_rewards);

-- สิทธิ์ที่แจกเมื่อขึ้นระดับ
INSERT INTO crm_tier_rewards (tier_id, reward_id, qty, valid_days)
SELECT t.id, w.id, v.qty, 365 FROM (VALUES
  (2, 'BIRTHDAY PRIVILEDGE', 1), (2, 'JEWELLERY SPA + FITTING SERVICE', 2),
  (3, 'JEWELLERY SPA + FITTING SERVICE', 3), (3, 'PRIVATE EVENT INVITATION', 999), (3, 'PRIORITY SERVICE', 999), (3, 'BIRTHDAY PRIVILEDGE', 1),
  (4, 'FAMILY CIRCLE BENEFITS', 999), (4, 'PERSONAL JEWELLERY ADVISOR', 1), (4, 'PRIORITY SERVICE', 1), (4, 'PRIVATE EVENT INVITATION', 1),
  (4, 'BIRTHDAY / NEW YEAR & X''MAS PRIVILEDGE', 1), (4, 'JEWELLERY SPA + FITTING SERVICE', 1)
) AS v(level, name, qty)
JOIN crm_tiers t ON t.level = v.level
JOIN crm_rewards w ON w.name_th = v.name
WHERE NOT EXISTS (SELECT 1 FROM crm_tier_rewards);

-- แพ็กเกจ Service 3 ครั้ง
WITH p AS (
  INSERT INTO crm_packages (name_th, name_en) SELECT 'Service 3 ครั้ง', 'Service x3'
  WHERE NOT EXISTS (SELECT 1 FROM crm_packages) RETURNING id
)
INSERT INTO crm_package_items (package_id, reward_id, qty)
SELECT p.id, w.id, 3 FROM p JOIN crm_rewards w ON w.name_th = 'service';

-- ตั้งค่า QR : อายุ 1 วัน (หน้าพนักงานของ Choco ตั้งหมดอายุวันถัดไป)
INSERT INTO crm_settings (key, value) VALUES ('qr', '{"expire_days": 1, "allow_non_member": false}')
ON CONFLICT (key) DO NOTHING;

COMMIT;
