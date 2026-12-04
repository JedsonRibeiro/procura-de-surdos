-- PROCURA DE SURDOS — Etapa 3: cadastro por link (sem login) e acesso cumulativo
-- Cole no Supabase: SQL Editor > New query > Run  (rode UMA vez; pode rodar de novo sem problema)

alter table congregations add column if not exists access_code text;
update congregations
   set access_code = substr(md5(random()::text || id::text || clock_timestamp()::text), 1, 12)
 where access_code is null;
alter table congregations alter column access_code
  set default substr(md5(random()::text || clock_timestamp()::text), 1, 12);
create unique index if not exists congregations_access_code_idx on congregations(access_code);

alter table people add column if not exists created_by_name text;

-- Libras também passa a poder cadastrar e confirmar (acesso cumulativo)
drop policy if exists "cadastrar pessoas" on people;
create policy "cadastrar pessoas" on people for insert to authenticated
  with check (my_role() in ('congregacao','grupo','admin_ls','admin') and status = 'indicacao'
              and can_see_congregation(congregation_id));
drop policy if exists "confirmar ou descartar" on people;
create policy "confirmar ou descartar" on people for update to authenticated
  using (my_role() in ('grupo','admin_ls','admin') and can_see_congregation(congregation_id))
  with check (my_role() in ('grupo','admin_ls','admin') and can_see_congregation(congregation_id));

-- auxiliar interna: acha a congregação pelo código do link
create or replace function cong_by_code(p_code text) returns congregations
language sql stable security definer set search_path = public as $$
  select * from congregations where access_code = p_code and active;
$$;
revoke all on function cong_by_code(text) from public, anon, authenticated;

create or replace function cad_info(p_code text) returns json
language plpgsql stable security definer set search_path = public as $$
declare c congregations; r text;
begin
  select * into c from cong_by_code(p_code);
  if c.id is null then raise exception 'Link inválido'; end if;
  select name into r from regions where id = c.region_id;
  return (select json_build_object(
    'id', c.id, 'name', c.name, 'region', r, 'goal', c.goal,
    'anteriores',  count(*) filter (where status = 'anterior'),
    'indicacoes',  count(*) filter (where status = 'indicacao'),
    'confirmados', count(*) filter (where status = 'confirmado'),
    'descartados', count(*) filter (where status = 'descartado'))
    from people where congregation_id = c.id);
end $$;

create or replace function cad_list(p_code text) returns json
language plpgsql stable security definer set search_path = public as $$
declare c congregations;
begin
  select * into c from cong_by_code(p_code);
  if c.id is null then raise exception 'Link inválido'; end if;
  return coalesce((select json_agg(x order by x.created_at desc) from (
    select id, name, street, number, district, lat, lng, notes, status, created_at,
           congregation_id, created_by_name
      from people where congregation_id = c.id and status <> 'anterior'
      order by created_at desc limit 300) x), '[]'::json);
end $$;

-- confere duplicado em toda a congregação de Libras
create or replace function cad_dup(p_code text, p_name text, p_street text, p_number text) returns json
language plpgsql stable security definer set search_path = public as $$
declare c congregations; p people;
begin
  select * into c from cong_by_code(p_code);
  if c.id is null then raise exception 'Link inválido'; end if;
  select x.* into p from people x
   where x.region_id = c.region_id and (
     (p_name is not null and p_name <> '' and p_name <> 'não informado' and lower(x.name) = lower(p_name)) or
     (coalesce(p_street,'') <> '' and coalesce(p_number,'') <> ''
        and lower(x.street) = lower(p_street) and x.number = p_number))
   limit 1;
  if p.id is null then return null; end if;
  return json_build_object('name', p.name);
end $$;

create or replace function cad_add(
  p_code text, p_name text, p_street text, p_number text, p_district text,
  p_lat double precision, p_lng double precision, p_notes text, p_by text
) returns uuid language plpgsql security definer set search_path = public as $$
declare c congregations; nid uuid;
begin
  select * into c from cong_by_code(p_code);
  if c.id is null then raise exception 'Link inválido'; end if;
  insert into people(name, street, number, district, congregation_id, region_id, lat, lng, notes, status, created_by_name)
  values (left(coalesce(nullif(trim(p_name),''),'não informado'),120), left(p_street,160), left(p_number,20),
          left(p_district,80), c.id, c.region_id, p_lat, p_lng, left(p_notes,500), 'indicacao', left(p_by,120))
  returning id into nid;
  return nid;
end $$;

create or replace function cad_edit(
  p_code text, p_id uuid, p_name text, p_street text, p_number text, p_district text,
  p_lat double precision, p_lng double precision, p_notes text
) returns text language plpgsql security definer set search_path = public as $$
declare c congregations; n int;
begin
  select * into c from cong_by_code(p_code);
  if c.id is null then raise exception 'Link inválido'; end if;
  update people set
    name = left(coalesce(nullif(trim(p_name),''),'não informado'),120),
    street = left(p_street,160), number = left(p_number,20), district = left(p_district,80),
    lat = p_lat, lng = p_lng, notes = left(p_notes,500)
  where id = p_id and congregation_id = c.id and status = 'indicacao';
  get diagnostics n = row_count;
  if n = 0 then raise exception 'Só é possível editar indicações ainda pendentes'; end if;
  return 'ok';
end $$;

grant execute on function cad_info(text), cad_list(text), cad_dup(text,text,text,text),
  cad_add(text,text,text,text,text,double precision,double precision,text,text),
  cad_edit(text,uuid,text,text,text,text,double precision,double precision,text)
  to anon, authenticated;

-- conferência: deve listar as congregações com seus códigos
select name, access_code from congregations order by name;
