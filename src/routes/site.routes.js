import { getDraft,saveDraft,resolveSavedDocuments } from '../controllers/applicationDraft.controller.js';
import { submitApplication, currentApplication } from '../controllers/application.controller.js';
import { authorize } from '../middleware/auth.middleware.js';
import { Router } from 'express';
import { publicCatalogue } from '../controllers/membershipCatalogue.controller.js';
import { sendEnquiry, sendSubjectRequest } from '../controllers/site.controller.js';
import { supportLimiter } from '../middleware/rateLimit.middleware.js';
import { publicContact,publicOpenings,receiveGuestBugReport } from '../controllers/siteAdmin.controller.js';
import {publicFaqs} from '../controllers/faq.controller.js';
import { tutorSlots, tutorsAtTime } from '../controllers/booking.controller.js';
import{publicPlatformSettings}from'../controllers/platformSettings.controller.js';

const router = Router();
router.get('/platform-settings',publicPlatformSettings);
router.get('/membership-catalogue',publicCatalogue);
router.get('/contact-details', publicContact);
router.get('/openings', publicOpenings);
router.get('/faqs',publicFaqs);
router.get('/tutors/:id/availability',tutorSlots);
router.get('/tutors/availability',tutorsAtTime);
router.post('/enquiries', supportLimiter, sendEnquiry);
router.post('/bug-reports', supportLimiter, receiveGuestBugReport);
router.post('/subject-requests', supportLimiter, sendSubjectRequest);
// Authentication and the larger, rate-limited JSON parser are installed before the global parser in app.js.
router.post('/tutor-applications', resolveSavedDocuments, submitApplication);
router.get('/tutor-application-draft', authorize, getDraft);
router.put('/tutor-application-draft', saveDraft);
router.get('/tutor-applications/me', authorize, currentApplication);
export default router;
