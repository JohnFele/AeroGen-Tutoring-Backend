import test from 'node:test';
import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {renderLearningPdf} from '../src/services/reports/learningPdf.js';
import {renderLearningPdfAsync} from '../src/services/reports/renderWorker.js';
test('Branded report renders actual PDF bytes with embedded Unicode fonts and no blank footer pages',async()=>{
 const report=JSON.parse(await readFile(new URL('./fixtures/learning-report.json',import.meta.url),'utf8')),pdf=await renderLearningPdf(report),source=pdf.toString('latin1');
 assert.equal(source.slice(0,5),'%PDF-');assert.match(source,/\/FontFile2/);assert.equal((source.match(/\/Type \/Page\b/g)||[]).length,2);assert.ok(pdf.length>10000&&pdf.length<10485760);assert.doesNotMatch(source,/\/(?:JavaScript|Launch|EmbeddedFile)\b/);
 const empty=await renderLearningPdf({...report,goals:[],observations:{assessments:[],work:[],practice:[],notes:[]}});assert.ok(empty.length>10000);assert.equal((empty.toString('latin1').match(/\/Type \/Page\b/g)||[]).length,2);
 const worker=await renderLearningPdfAsync(report);assert.equal(worker.toString('latin1',0,5),'%PDF-');
 const long=structuredClone(report);long.goals=Array.from({length:4},()=>({...report.goals[0],criteria:report.goals[0].criteria.repeat(60)}));long.observations.assessments=Array.from({length:15},(_,i)=>report.observations.assessments[i%2]);
 const extended=await renderLearningPdf(long);assert.ok((extended.toString('latin1').match(/\/Type \/Page\b/g)||[]).length<=8,'Long criteria should flow across pages without the extra page caused by keeping whole paragraphs together.');
});
