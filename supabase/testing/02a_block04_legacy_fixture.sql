-- Fixture exclusivamente para validar o backfill legacy da migração do Bloco 05.
-- Execute depois dos testes de segurança do Bloco 04 e antes da migração.
begin;
insert into public.clients(id,name,phone) values
('f0900000-0000-4000-8000-000000000001','CLIENTE LEGACY FICTÍCIA','11999990002');
insert into public.calendar_entries(id,kind,client_id,title,starts_at,ends_at,status,amount_cents,paid)
values ('f0900000-0000-4000-8000-000000000010','appointment','f0900000-0000-4000-8000-000000000001','ATENDIMENTO PAGO LEGADO','2039-08-12 10:00-03','2039-08-12 11:00-03','completed',4321,true);
commit;
