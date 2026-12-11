import {parentPort,workerData} from 'node:worker_threads';
import {renderLearningPdf} from './learningPdf.js';
try{const bytes=Uint8Array.from(await renderLearningPdf(workerData));parentPort.postMessage({bytes},[bytes.buffer])}
catch(error){parentPort.postMessage({error:error.message==='Choose a shorter reporting period.'?'REPORT_TOO_LARGE':'RENDER_FAILED'})}
