alter table public.profiles add column curriculum_codes text[] not null default '{}',
 add column study_subject_ids bigint[] not null default '{}',add column study_institution text,add column study_programme text;
alter table public.subjects add column is_active boolean not null default true;
create table public.subject_education_levels(subject_id bigint,level_code text);
create table public.education_pathways(code text primary key,details jsonb);
create table public.teaching_subject_options_by_level(curriculum_code text,subject_id bigint,level_code text);
insert into public.education_levels(code,name) values('fet','High school · Grades 10–12'),('undergraduate','University · Undergraduate');
insert into public.education_pathways values('caps-dbe','{"name":"CAPS · DBE"}'),('higher-private','{"name":"Private higher education"}');
insert into public.teaching_subject_options_by_level values('caps-dbe',1,'fet'),('caps-dbe',2,'fet'),('caps-dbe',3,'fet'),('higher-private',1,'undergraduate');
insert into public.subject_education_levels values(1,'fet'),(2,'fet'),(3,'fet'),(1,'undergraduate');
