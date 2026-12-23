-- Arena Total: SOMENTE objetos novos com prefixo at_. Nenhuma tabela que já existe no projeto é alterada.
-- Projeto Supabase: Smart Finance Family.

create table public.at_arenas(
  id uuid primary key default gen_random_uuid(),
  nome text not null default 'Minha Arena',
  codigo text not null unique default upper(substr(replace(gen_random_uuid()::text,'-',''),1,6)),
  dono uuid not null default auth.uid() references auth.users(id) on delete cascade,
  criado timestamptz not null default now()
);
create table public.at_membros(
  arena_id uuid not null references public.at_arenas(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  papel text not null check (papel in ('dono','gerente','caixa','garcom','cozinha','professor','pendente')),
  nome text not null default '',
  email text not null default '',
  criado timestamptz not null default now(),
  primary key (arena_id,user_id)
);
create index at_membros_user_idx on public.at_membros(user_id);
create table public.at_convites(
  arena_id uuid not null references public.at_arenas(id) on delete cascade,
  email text not null check (email = lower(email)),
  papel text not null check (papel in ('gerente','caixa','garcom','cozinha','professor')),
  criado_por uuid not null default auth.uid() references auth.users(id) on delete cascade,
  criado timestamptz not null default now(),
  primary key (arena_id,email)
);
create index at_convites_email_idx on public.at_convites(email);
create table public.at_registros(
  arena_id uuid not null references public.at_arenas(id) on delete cascade,
  tipo text not null check (tipo in ('cfg','cx','caixa','quadra','plano','prof','produto','torneio','reserva','cliente','aluno','turma','comanda','pedido','ponto','espaco','locacao')),
  id text not null,
  dados jsonb not null default '{}'::jsonb,
  apagado boolean not null default false,
  atualizado timestamptz not null default now(),
  atualizado_por uuid default auth.uid(),
  primary key (arena_id,tipo,id)
);
create index at_registros_arena_idx on public.at_registros(arena_id,atualizado);

-- Papel do usuário logado na arena (null se não for membro aceito)
create function public.at_papel(a uuid) returns text language sql stable security definer set search_path=public as $$
  select papel from public.at_membros where arena_id=a and user_id=auth.uid() and papel<>'pendente'
$$;
create function public.at_pode(a uuid, t text) returns boolean language sql stable security definer set search_path=public as $$
  select case public.at_papel(a)
    when 'dono' then true when 'gerente' then true
    when 'caixa' then t in ('cx','caixa','produto','torneio','reserva','cliente','aluno','comanda','pedido','locacao')
    when 'garcom' then t in ('reserva','cliente','comanda','pedido')
    when 'cozinha' then t in ('pedido')
    when 'professor' then t in ('reserva','cliente','aluno','turma')
    else false end
$$;
create function public.at_le(a uuid, t text) returns boolean language sql stable security definer set search_path=public as $$
  select case when public.at_papel(a) is null then false
    when t in ('caixa','cx','locacao','espaco') then public.at_papel(a) in ('dono','gerente','caixa')
    else true end
$$;

-- Quem cria a arena vira dono
create function public.at_arena_dono() returns trigger language plpgsql security definer set search_path=public as $$
begin
  insert into public.at_membros(arena_id,user_id,papel,nome,email)
  select new.id,new.dono,'dono',coalesce(u.raw_user_meta_data->>'full_name',u.raw_user_meta_data->>'name',''),coalesce(u.email,'')
  from auth.users u where u.id=new.dono;
  return new;
end $$;
create trigger at_arena_dono_trg after insert on public.at_arenas for each row execute function public.at_arena_dono();

-- Entrar com o código da arena: fica pendente até o dono escolher o papel
create function public.at_entrar_codigo(cod text) returns uuid language plpgsql security definer set search_path=public as $$
declare a uuid;
begin
  if auth.uid() is null then raise exception 'login necessário'; end if;
  select id into a from public.at_arenas where codigo=upper(trim(cod));
  if a is null then return null; end if;
  insert into public.at_membros(arena_id,user_id,papel,nome,email)
  select a,u.id,'pendente',coalesce(u.raw_user_meta_data->>'full_name',u.raw_user_meta_data->>'name',''),coalesce(u.email,'')
  from auth.users u where u.id=auth.uid()
  on conflict (arena_id,user_id) do nothing;
  return a;
end $$;

-- Aceitar convites feitos para o e-mail da conta Google
create function public.at_aceitar_convites() returns integer language plpgsql security definer set search_path=public as $$
declare n integer:=0; em text;
begin
  if auth.uid() is null then return 0; end if;
  select lower(email) into em from auth.users where id=auth.uid();
  if em is null or em='' then return 0; end if;
  insert into public.at_membros(arena_id,user_id,papel,nome,email)
  select c.arena_id,u.id,c.papel,coalesce(u.raw_user_meta_data->>'full_name',u.raw_user_meta_data->>'name',''),em
  from public.at_convites c join auth.users u on u.id=auth.uid() where c.email=em
  on conflict (arena_id,user_id) do update set papel=excluded.papel where public.at_membros.papel='pendente';
  get diagnostics n=row_count;
  delete from public.at_convites where email=em;
  return n;
end $$;

alter table public.at_arenas enable row level security;
alter table public.at_membros enable row level security;
alter table public.at_convites enable row level security;
alter table public.at_registros enable row level security;

create policy at_arenas_sel on public.at_arenas for select to authenticated
  using (dono=auth.uid() or exists(select 1 from public.at_membros m where m.arena_id=at_arenas.id and m.user_id=auth.uid()));
create policy at_arenas_ins on public.at_arenas for insert to authenticated with check (dono=auth.uid());
create policy at_arenas_upd on public.at_arenas for update to authenticated
  using (public.at_papel(id) in ('dono','gerente')) with check (public.at_papel(id) in ('dono','gerente'));
create policy at_arenas_del on public.at_arenas for delete to authenticated using (dono=auth.uid());

create policy at_membros_sel on public.at_membros for select to authenticated
  using (user_id=auth.uid() or public.at_papel(arena_id) is not null);
create policy at_membros_upd on public.at_membros for update to authenticated
  using (public.at_papel(arena_id) in ('dono','gerente') and papel<>'dono')
  with check (public.at_papel(arena_id) in ('dono','gerente') and papel<>'dono');
create policy at_membros_del on public.at_membros for delete to authenticated
  using (papel<>'dono' and (user_id=auth.uid() or public.at_papel(arena_id) in ('dono','gerente')));

create policy at_convites_all on public.at_convites for all to authenticated
  using (public.at_papel(arena_id) in ('dono','gerente'))
  with check (public.at_papel(arena_id) in ('dono','gerente'));

create policy at_registros_sel on public.at_registros for select to authenticated using (public.at_le(arena_id,tipo));
create policy at_registros_ins on public.at_registros for insert to authenticated with check (public.at_pode(arena_id,tipo));
create policy at_registros_upd on public.at_registros for update to authenticated
  using (public.at_pode(arena_id,tipo)) with check (public.at_pode(arena_id,tipo));

revoke all on function public.at_entrar_codigo(text) from public, anon;
revoke all on function public.at_aceitar_convites() from public, anon;
grant execute on function public.at_entrar_codigo(text) to authenticated;
grant execute on function public.at_aceitar_convites() to authenticated;
grant select,insert,update,delete on public.at_arenas,public.at_membros,public.at_convites,public.at_registros to authenticated;

alter publication supabase_realtime add table public.at_registros, public.at_membros;

-- Pendente (precisa de confirmação no Supabase): excluir conta pelo app
-- create function public.at_apagar_minha_conta() returns void language plpgsql security definer set search_path=public as $$
-- begin
--   if auth.uid() is null then raise exception 'login necessário'; end if;
--   delete from public.at_arenas where dono=auth.uid();
--   delete from public.at_membros where user_id=auth.uid();
--   delete from public.at_convites where criado_por=auth.uid();
-- end $$;
-- revoke all on function public.at_apagar_minha_conta() from public, anon;
-- grant execute on function public.at_apagar_minha_conta() to authenticated;

-- PIN de segurança do dono (cifrado com bcrypt) e Resetar tudo
create table public.at_seguranca(
  arena_id uuid primary key references public.at_arenas(id) on delete cascade,
  pin_hash text not null, erros int not null default 0, bloqueado_ate timestamptz, atualizado timestamptz not null default now());
alter table public.at_seguranca enable row level security; -- sem políticas: só as funções mexem
create function public.at_tem_pin(a uuid) returns boolean language sql stable security definer set search_path=public as $$
  select public.at_papel(a)='dono' and exists(select 1 from public.at_seguranca where arena_id=a) $$;
-- at_confere_pin2 (5 erros bloqueiam 15 min), at_definir_pin2 (só dono, 6 números, pede o atual para trocar)
-- e at_resetar2 (só dono, nome da arena + PIN; marca todos os registros como apagados): ver migração at_pin_v2_com_bloqueio
