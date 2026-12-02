// ═══════════════════════════════════════════════════════════════
// routes/crm.js — Anakyn CRM เฟส 1
// ทุกเส้นทางต้องล็อกอินด้วยบัญชี แอดมิน/พนักงาน (บัญชี Partner เข้าไม่ได้)
// เส้นทางที่ "ยกเลิกแต้มย้อนหลัง / ตั้งค่า" ให้แอดมินเท่านั้น · แต้มพิเศษ/ปรับแต้ม พนักงานทำได้ (เหมือน ChocoCRM — พี่ยืนยัน 2 ธ.ค. 2569)
// เพิ่มใน server.js:  app.use("/api/crm", require("./routes/crm"));
// ═══════════════════════════════════════════════════════════════
const express = require("express");
const router = express.Router();
const { requireAuth, requireRole } = require("../middleware/auth");
const c = require("../controllers/crmController");

const admin = requireRole("admin");
// id ของลูกค้าเป็น UUID — กันค่ามั่วตั้งแต่ต้นทาง จะได้ไม่ไปพังที่ฐานข้อมูล
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
router.param("id", (req, res, next, v) => {
  if (req.route.path.startsWith("/members/") && !UUID.test(v)) return res.status(400).json({ error: "รหัสสมาชิกไม่ถูกต้อง" });
  next();
});

router.use(requireAuth);
router.use(requireRole("admin", "staff"));   // กัน Partner ดูข้อมูลสมาชิก

router.get("/dashboard", c.dashboard);
router.get("/consent", c.currentConsent);
router.get("/audit", admin, c.listAudit);
router.get("/followups", c.followups);
router.get("/reports", admin, c.listReports);
router.get("/reports/:key", admin, c.runReport);
router.get("/chart", admin, c.chartSeries);
router.get("/redemptions", admin, c.listRedemptions);

router.get("/members", c.listMembers);
router.get("/members/lookup", c.lookupMember);
router.post("/members", c.registerMember);
router.get("/members/:id", c.getMember);
router.patch("/members/:id", c.updateMember);
router.patch("/members/:id/status", admin, c.setMemberStatus);

router.post("/members/:id/earn", c.earnPoints);
router.post("/members/:id/adjust", c.adjustPoints);
router.post("/ledger/:id/cancel", admin, c.cancelLedger);

router.get("/rewards", c.listRewards);
router.post("/rewards", admin, c.createReward);
router.patch("/rewards/:id", admin, c.updateReward);
router.post("/members/:id/redeem", c.redeemReward);
router.post("/redemptions/use", c.useRedemption);
router.post("/redemptions/:id/cancel", c.cancelRedemption);

router.post("/members/:id/wishlist", c.addWish);
router.delete("/members/:id/wishlist/:wishId", c.removeWish);

router.get("/tiers", c.listTiers);
router.post("/tiers/maintenance", admin, c.runTierMaintenance);
router.patch("/tiers/:id", admin, c.updateTier);
router.put("/tiers/:id/rewards", admin, c.setTierRewards);
router.get("/rules", c.getRule);
router.post("/rules", admin, c.setRule);
router.get("/welcome", c.getWelcome);
router.post("/welcome", admin, c.setWelcome);

router.get("/packages", c.listPackages);
router.post("/packages", admin, c.savePackage);
router.patch("/packages/:id", admin, c.savePackage);
router.post("/members/:id/packages", c.openPackage);
router.get("/members/:id/activity", c.memberActivity);

router.get("/qr", c.listQr);
router.post("/qr", c.createQr);
router.post("/qr/claim", c.claimQr);
router.get("/qr/templates", c.listQrTemplates);
router.post("/qr/templates", c.createQrTemplate);
router.delete("/qr/templates/:id", admin, c.deleteQrTemplate);
router.post("/qr/:id/cancel", c.cancelQr);

module.exports = router;
