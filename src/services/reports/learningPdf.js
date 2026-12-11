import {PDFDocument} from 'pdfkit';
import {fileURLToPath} from 'node:url';
const font=name=>fileURLToPath(new URL('../../assets/fonts/NotoSans-'+name+'.ttf',import.meta.url));
const ink='#14243b',muted='#526176',purple='#7035b5',gold='#f6bc35';
const stamp=value=>new Intl.DateTimeFormat('en-ZA',{timeZone:'Africa/Johannesburg',dateStyle:'medium',timeStyle:'short'}).format(new Date(value))+' SAST';
const number=value=>Number.isFinite(value)?String(value):'Not recorded';
const clean=value=>String(value??'Not provided').replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F]/g,'').replace(/[\u2011\u2013\u2014]/g,'-');
export async function renderLearningPdf(report){
 const doc=new PDFDocument({size:'A4',margins:{top:82,bottom:58,left:48,right:48},bufferPages:true,compress:true,
  info:{Title:'AeroGen learning progress report',Author:'AeroGen Tutoring',Subject:'Private period-specific learning record',CreationDate:new Date(report.generatedAt)}});
 doc.registerFont('Body',font('Regular'));doc.registerFont('Strong',font('Bold'));
 const chunks=[];let bytes=0;
 const output=new Promise((resolve,reject)=>{doc.on('data',chunk=>{bytes+=chunk.length;if(bytes>10485760)doc.destroy(Error('Choose a shorter reporting period.'));else chunks.push(chunk)});doc.on('error',reject);doc.on('end',()=>resolve(Buffer.concat(chunks)))});
 const width=doc.page.width-96;
 function header(){
  doc.font('Strong').fontSize(10).fillColor(ink).text('AEROGEN TUTORING',48,30,{width});doc.font('Body').fontSize(8).fillColor(muted).text('Learning & performance  /  Private report',48,47,{width});doc.moveTo(48,65).lineTo(doc.page.width-48,65).lineWidth(2).strokeColor(gold).stroke();doc.x=48;doc.y=82;
 }
 doc.on('pageAdded',()=>{if(doc.bufferedPageRange().count>80)throw Error('Choose a shorter reporting period.')});
 function space(height=40){if(doc.y+height>doc.page.height-62)doc.addPage()}
 function text(value,{size=9,bold=false,color=ink,gap=7}={}){
  doc.font(bold?'Strong':'Body').fontSize(size).fillColor(color);const body=clean(value),height=doc.heightOfString(body,{width,lineGap:3});if(height<180)space(height+gap);
  doc.text(body,48,doc.y,{width,lineGap:3});doc.y+=gap;
 }
 function section(title){space(110);doc.y+=8;text(title,{size:12,bold:true,color:purple,gap:10})}
 function comparison(result,target){
  space(82);const y=doc.y,cell=(width-16)/3;
  [['Period baseline',result.baseline],['Period latest',result.current],['Agreed target',target]].forEach(([label,value],i)=>{const x=48+i*(cell+8);doc.roundedRect(x,y,cell,54,5).fill('#f1f4f8');doc.font('Body').fontSize(8).fillColor(muted).text(label,x+10,y+8,{width:cell-20});doc.font('Strong').fontSize(16).fillColor(ink).text(value==null?'Not recorded':number(value)+'%',x+10,y+25,{width:cell-20})});doc.y=y+65;
  if(result.progress!=null){doc.roundedRect(48,doc.y,width,4,2).fill('#e4e7ef');if(result.progress>0)doc.roundedRect(48,doc.y,width*Math.min(100,result.progress)/100,4,2).fill(purple);doc.y+=12;text(result.progress+'% of this period’s baseline-to-target gap closed',{size:8,color:muted})}
 }
 try{
  const y=doc.y;doc.roundedRect(48,y,width,72,6).fill(ink);doc.font('Strong').fontSize(20).fillColor('#ffffff').text('Learning progress report',64,y+15,{width:width-32});doc.font('Body').fontSize(9).fillColor('#f8cf6a').text('Evidence, goals and next steps',64,y+46,{width:width-32});doc.y=y+88;
  text(report.plan.studentName,{size:15,bold:true});text(report.plan.subject||report.plan.educationSnapshot?.subjectName||report.plan.title,{size:12,bold:true});text([report.plan.title,report.plan.level,report.plan.context].filter(Boolean).join(' | '),{color:muted});
  text('Reporting period: '+report.period.from+' to '+report.period.to+(report.period.through!==report.period.to?' (records through '+report.period.through+')':''),{bold:true});
  text('Generated: '+stamp(report.generatedAt)+'\nData as of: '+stamp(report.dataAsOf)+'\nPrepared for: '+report.requestedBy.name+' ('+report.requestedBy.role+')',{size:8,color:muted});
  if(report.scheduledFor)text('Scheduled delivery: '+stamp(report.scheduledFor)+' | Delivery time zone: '+report.deliveryTimeZone,{size:8,color:muted});
  text('This is a dated snapshot of records available at generation, including later reviews/corrections to evidence dated in the selected period. Current agreed goal criteria and profile context are shown; this is not a reconstruction of a past profile or an official school transcript.',{size:8,color:muted});
  section('Goals and measured progress');
  if(!report.goals.length)text('No goals are recorded for this subject plan. No improvement has been inferred.',{color:muted});
  for(const goal of report.goals){
   const r=goal.result;space(115);text(goal.title,{size:11,bold:true});text((r.source==='self_recorded'?'Self-recorded - not tutor-verified':r.metric==='habit'?'Agreed practice - separate from academic achievement':'Shared goal - verified evidence required for comparison')+' | Goal revision '+(goal.goalRevision??'not agreed'),{size:8,color:muted});
   text('Criteria: '+goal.criteria,{size:9});text('Goal status at generation: '+goal.currentStatus+' | Review/target: '+(goal.dueDate||'Not set'),{size:8,color:muted});
   if(r.metric==='score'){
    comparison(r,goal.target);text(r.change==null?'Comparable follow-up evidence is needed before reporting a change.':'Change within period: '+(r.change>0?'+':'')+r.change+' percentage points.',{bold:true});
   }
   text(r.detail,{color:muted});text('Observations: '+r.sampleCount+' | Qualifying checks: '+r.qualifyingCount+' / '+r.requiredCount+(r.minimumGapDays?' | Minimum gap: '+r.minimumGapDays+' days':''),{size:8,color:muted});
   text(r.academicAchievement?'Academic achievement confirmed within this period.':r.source==='self_recorded'?'Self-recorded results do not become tutor-verified achievements.':r.metric==='habit'?'Task completion measures practice; it does not establish a higher mark or mastered skill.':'Meeting a target and formal tutor confirmation are separate; no academic achievement is claimed here.',{size:8,color:muted});
   doc.moveTo(48,doc.y).lineTo(doc.page.width-48,doc.y).lineWidth(.5).strokeColor('#dbe1e9').stroke();doc.y+=10;
  }
  section('Original assessment results');
  if(!report.observations.assessments.length)text('No assessment results are dated in this period. Missing results are not represented as zero.',{color:muted});
  for(const a of report.observations.assessments){space(65);text(a.date+' | '+a.title,{bold:true});text(number(a.score)+' / '+number(a.maxScore)+' ('+(a.percentage==null?'Not scored':number(a.percentage)+'%')+') | '+(a.source==='Self-recorded'?'Self-recorded - not tutor-verified':a.verified&&a.reviewed?'Verified and reviewed':'Unverified or awaiting review'));
   text([a.source||'Source not provided',a.conditions||'Conditions not provided',a.comparable?'Comparable scope':'Different/unconfirmed scope',a.category||'Category not provided'].join(' | '),{size:8,color:muted})}
  section('Skill evidence and practice');
  if(!report.observations.work.length)text('No skill/work observations are dated in this period.',{color:muted});
  for(const work of report.observations.work){text(work.date+' | '+(work.title||'Work observation'),{bold:true});text([work.source==='Self-recorded'?'Self-recorded - not tutor-verified':work.status||'Awaiting review',work.selfLevel||work.level||work.skillLevel||'No assessed level',work.conditions||'Conditions not provided'].join(' | '),{size:8,color:muted});if(work.feedback)text(work.feedback)}
  text('Practice tasks dated in period: '+report.observations.practice.length+' | Currently marked complete: '+report.observations.practice.filter(row=>row.completed).length,{bold:true});
  text('Practice counts use task dates and completion state known at generation. They are not grades or a count of completion events during the period.',{size:8,color:muted});
  section('Feedback and next steps');
  if(!report.observations.notes.length)text('No feedback or reflections are dated in this period. Agree the next step with the learner/tutor; this report does not invent a recommendation.',{color:muted});
  for(const note of report.observations.notes){text(note.date+' | '+(note.fromTutor?'Tutor feedback':'Learner reflection'),{bold:true});if(note.notes)text(note.notes);if(note.nextStep)text('Next step: '+note.nextStep)}
  section('How to read this report');text('Comparisons stay within one subject plan and one agreed goal. No cross-subject average is calculated. Verified/shared, self-recorded, skill and practice measures remain separate. Period baselines use the first qualifying observation inside the period, not an earlier lifetime baseline. A single observation cannot prove improvement.',{size:8,color:muted});
  text('Private educational information. Store and share this downloaded copy only with authorised people. Once downloaded, access to the local copy cannot be revoked by AeroGen.',{size:8,color:muted});
  const range=doc.bufferedPageRange();for(let n=0;n<range.count;n++){doc.switchToPage(n);header();const bottom=doc.page.margins.bottom;doc.page.margins.bottom=0;doc.font('Body').fontSize(7).fillColor(muted).text('AeroGen Tutoring | '+report.reportId+' | '+(n+1)+' / '+range.count,48,doc.page.height-36,{width,lineBreak:false});doc.page.margins.bottom=bottom}
  doc.end();return await output;
 }catch(error){doc.destroy(error);await output.catch(()=>{});throw error}
}
