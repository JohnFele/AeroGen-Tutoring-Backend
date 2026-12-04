import { Router } from "express";
import userRoutes from "./user.routes.js";
import siteRoutes from './site.routes.js';
import adminRoutes from './admin.routes.js';
import workspaceRoutes from './workspace.routes.js';
import { guardianControllers } from '../controllers/learnerConsent.controller.js';
import { authLimiter } from '../middleware/rateLimit.middleware.js';

const router = Router();
router.post('/guardian/resume',authLimiter,guardianControllers.resend);
router.post('/guardian/action',authLimiter,guardianControllers.action);

router.use("/users", userRoutes);
router.use('/site', siteRoutes);
router.use('/admin',adminRoutes);
router.use('/workspace',workspaceRoutes);

export default router;
