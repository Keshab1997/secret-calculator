-- Applied to itjjtddqhswhlbzutocy via the Supabase connector.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('chat-media', 'chat-media', false, 5242908, array['application/octet-stream']);
create table public.chat_media_upload_limits (
 room text not null, window_start timestamptz not null,
 uploads integer not null default 0, primary key(room, window_start)
);
alter table public.chat_media_upload_limits enable row level security;
revoke all on public.chat_media_upload_limits from anon, authenticated;
create or replace function public.reserve_chat_media_upload(p_room text)
returns boolean language plpgsql security definer set search_path = '' as $$
declare n integer;
begin
 if p_room !~ '^[A-Z0-9]{6}$' then return false; end if;
 if (select coalesce(sum((metadata->>'size')::bigint),0) from storage.objects
     where bucket_id='chat-media') > 838860800 then return false; end if;
 insert into public.chat_media_upload_limits(room,window_start,uploads)
 values(p_room,date_trunc('hour',now()),1)
 on conflict(room,window_start) do update
 set uploads=chat_media_upload_limits.uploads+1 returning uploads into n;
 delete from public.chat_media_upload_limits where window_start < now()-interval '2 days';
 return n <= 30;
end; $$;
revoke all on function public.reserve_chat_media_upload(text) from public, anon, authenticated;
grant execute on function public.reserve_chat_media_upload(text) to service_role;
