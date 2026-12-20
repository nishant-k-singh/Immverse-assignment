--
-- PostgreSQL database dump
--

\restrict B9jxCLacqQXdJwtauc6xLMTTyqzweZoih8cKcPtEiw6lZ7vGu7c3JEfBfwj3BDi

-- Dumped from database version 16.16
-- Dumped by pg_dump version 16.16

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

ALTER TABLE IF EXISTS ONLY public.stub_job_results DROP CONSTRAINT IF EXISTS stub_job_results_pkey;
ALTER TABLE IF EXISTS ONLY public.schema_migrations_demo DROP CONSTRAINT IF EXISTS schema_migrations_demo_pkey;
ALTER TABLE IF EXISTS ONLY public.orders_demo DROP CONSTRAINT IF EXISTS orders_demo_pkey;
ALTER TABLE IF EXISTS ONLY public.backup_verification_marker DROP CONSTRAINT IF EXISTS backup_verification_marker_pkey;
ALTER TABLE IF EXISTS public.orders_demo ALTER COLUMN id DROP DEFAULT;
ALTER TABLE IF EXISTS public.backup_verification_marker ALTER COLUMN id DROP DEFAULT;
DROP TABLE IF EXISTS public.stub_job_results;
DROP TABLE IF EXISTS public.schema_migrations_demo;
DROP SEQUENCE IF EXISTS public.orders_demo_id_seq;
DROP TABLE IF EXISTS public.orders_demo;
DROP SEQUENCE IF EXISTS public.backup_verification_marker_id_seq;
DROP TABLE IF EXISTS public.backup_verification_marker;
SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: backup_verification_marker; Type: TABLE; Schema: public; Owner: appuser
--

CREATE TABLE public.backup_verification_marker (
    id integer NOT NULL,
    note text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


ALTER TABLE public.backup_verification_marker OWNER TO appuser;

--
-- Name: backup_verification_marker_id_seq; Type: SEQUENCE; Schema: public; Owner: appuser
--

CREATE SEQUENCE public.backup_verification_marker_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.backup_verification_marker_id_seq OWNER TO appuser;

--
-- Name: backup_verification_marker_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: appuser
--

ALTER SEQUENCE public.backup_verification_marker_id_seq OWNED BY public.backup_verification_marker.id;


--
-- Name: orders_demo; Type: TABLE; Schema: public; Owner: appuser
--

CREATE TABLE public.orders_demo (
    id integer NOT NULL,
    customer_name text NOT NULL,
    amount_cents integer NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    full_name text
);


ALTER TABLE public.orders_demo OWNER TO appuser;

--
-- Name: orders_demo_id_seq; Type: SEQUENCE; Schema: public; Owner: appuser
--

CREATE SEQUENCE public.orders_demo_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.orders_demo_id_seq OWNER TO appuser;

--
-- Name: orders_demo_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: appuser
--

ALTER SEQUENCE public.orders_demo_id_seq OWNED BY public.orders_demo.id;


--
-- Name: schema_migrations_demo; Type: TABLE; Schema: public; Owner: appuser
--

CREATE TABLE public.schema_migrations_demo (
    filename text NOT NULL,
    applied_at timestamp with time zone DEFAULT now() NOT NULL,
    applied_by text NOT NULL
);


ALTER TABLE public.schema_migrations_demo OWNER TO appuser;

--
-- Name: stub_job_results; Type: TABLE; Schema: public; Owner: appuser
--

CREATE TABLE public.stub_job_results (
    job_id text NOT NULL,
    worker_version text NOT NULL,
    duration_ms integer NOT NULL,
    completed_at timestamp with time zone DEFAULT now() NOT NULL
);


ALTER TABLE public.stub_job_results OWNER TO appuser;

--
-- Name: backup_verification_marker id; Type: DEFAULT; Schema: public; Owner: appuser
--

ALTER TABLE ONLY public.backup_verification_marker ALTER COLUMN id SET DEFAULT nextval('public.backup_verification_marker_id_seq'::regclass);


--
-- Name: orders_demo id; Type: DEFAULT; Schema: public; Owner: appuser
--

ALTER TABLE ONLY public.orders_demo ALTER COLUMN id SET DEFAULT nextval('public.orders_demo_id_seq'::regclass);


--
-- Data for Name: backup_verification_marker; Type: TABLE DATA; Schema: public; Owner: appuser
--

COPY public.backup_verification_marker (id, note, created_at) FROM stdin;
1	pre-backup-snapshot-2026-12-20 03:00:15.237036+00	2026-12-20 03:00:15.237036+00
2	pre-backup-snapshot-2026-12-20 03:00:25.073517+00	2026-12-20 03:00:25.073517+00
3	pre-backup-snapshot-2026-12-20 03:00:41.913408+00	2026-12-20 03:00:41.913408+00
\.


--
-- Data for Name: orders_demo; Type: TABLE DATA; Schema: public; Owner: appuser
--

COPY public.orders_demo (id, customer_name, amount_cents, created_at, full_name) FROM stdin;
1	Alice	1500	2026-12-20 04:06:04.923455+00	\N
2	Bob	2900	2026-12-20 04:06:04.923455+00	\N
3	Carol	4200	2026-12-20 04:06:04.923455+00	\N
\.


--
-- Data for Name: schema_migrations_demo; Type: TABLE DATA; Schema: public; Owner: appuser
--

COPY public.schema_migrations_demo (filename, applied_at, applied_by) FROM stdin;
v1/001_init.sql	2026-12-20 04:06:04.979875+00	mig-v1
v2_expand/002_expand_add_full_name.sql	2026-12-20 04:06:11.872605+00	mig-v2-expand
\.


--
-- Data for Name: stub_job_results; Type: TABLE DATA; Schema: public; Owner: appuser
--

COPY public.stub_job_results (job_id, worker_version, duration_ms, completed_at) FROM stdin;
eeb03184-a657-4600-b0ea-624899ce70a1	stub-v1	509	2026-12-20 02:00:44.647194+00
keda-burst-1-082634	stub-v2	2517	2026-12-20 02:56:37.589912+00
keda-burst-32-082636	stub-v2	2500	2026-12-20 02:56:40.134722+00
keda-burst-31-082636	stub-v2	2500	2026-12-20 02:56:42.832896+00
keda-burst-30-082636	stub-v2	2500	2026-12-20 02:56:45.401217+00
keda-burst-29-082636	stub-v2	2500	2026-12-20 02:56:47.938791+00
keda-burst-28-082636	stub-v2	2500	2026-12-20 02:56:48.681802+00
keda-burst-27-082636	stub-v2	2500	2026-12-20 02:56:48.704459+00
keda-burst-26-082635	stub-v2	2500	2026-12-20 02:56:48.711713+00
keda-burst-25-082635	stub-v2	2500	2026-12-20 02:56:50.484941+00
keda-burst-24-082635	stub-v2	2500	2026-12-20 02:56:51.353861+00
keda-burst-23-082635	stub-v2	2500	2026-12-20 02:56:51.382208+00
keda-burst-22-082635	stub-v2	2503	2026-12-20 02:56:51.399558+00
keda-burst-21-082635	stub-v2	2500	2026-12-20 02:56:53.020388+00
keda-burst-20-082635	stub-v2	2500	2026-12-20 02:56:53.902793+00
keda-burst-19-082635	stub-v2	2500	2026-12-20 02:56:53.923148+00
keda-burst-18-082635	stub-v2	2500	2026-12-20 02:56:53.928315+00
keda-burst-17-082635	stub-v2	2500	2026-12-20 02:56:55.543693+00
keda-burst-16-082635	stub-v2	2500	2026-12-20 02:56:56.44999+00
keda-burst-14-082635	stub-v2	2501	2026-12-20 02:56:56.460874+00
keda-burst-15-082635	stub-v2	2500	2026-12-20 02:56:56.465406+00
keda-burst-13-082635	stub-v2	2503	2026-12-20 02:56:58.38637+00
keda-burst-10-082635	stub-v2	2500	2026-12-20 02:56:59.079815+00
keda-burst-12-082635	stub-v2	2500	2026-12-20 02:56:59.104376+00
keda-burst-11-082635	stub-v2	2511	2026-12-20 02:56:59.112871+00
keda-burst-9-082635	stub-v2	2503	2026-12-20 02:57:00.936855+00
keda-burst-8-082635	stub-v2	2500	2026-12-20 02:57:01.637733+00
keda-burst-7-082635	stub-v2	2500	2026-12-20 02:57:01.642744+00
keda-burst-6-082635	stub-v2	2500	2026-12-20 02:57:01.666263+00
keda-burst-5-082635	stub-v2	2500	2026-12-20 02:57:03.46814+00
keda-burst-4-082635	stub-v2	2500	2026-12-20 02:57:03.931788+00
keda-burst-3-082634	stub-v2	2500	2026-12-20 02:57:03.964115+00
keda-burst-2-082634	stub-v2	2500	2026-12-20 02:57:03.971825+00
sigterm-drain-082709	stub-v2	12000	2026-12-20 02:57:21.309166+00
\.


--
-- Name: backup_verification_marker_id_seq; Type: SEQUENCE SET; Schema: public; Owner: appuser
--

SELECT pg_catalog.setval('public.backup_verification_marker_id_seq', 3, true);


--
-- Name: orders_demo_id_seq; Type: SEQUENCE SET; Schema: public; Owner: appuser
--

SELECT pg_catalog.setval('public.orders_demo_id_seq', 3, true);


--
-- Name: backup_verification_marker backup_verification_marker_pkey; Type: CONSTRAINT; Schema: public; Owner: appuser
--

ALTER TABLE ONLY public.backup_verification_marker
    ADD CONSTRAINT backup_verification_marker_pkey PRIMARY KEY (id);


--
-- Name: orders_demo orders_demo_pkey; Type: CONSTRAINT; Schema: public; Owner: appuser
--

ALTER TABLE ONLY public.orders_demo
    ADD CONSTRAINT orders_demo_pkey PRIMARY KEY (id);


--
-- Name: schema_migrations_demo schema_migrations_demo_pkey; Type: CONSTRAINT; Schema: public; Owner: appuser
--

ALTER TABLE ONLY public.schema_migrations_demo
    ADD CONSTRAINT schema_migrations_demo_pkey PRIMARY KEY (filename);


--
-- Name: stub_job_results stub_job_results_pkey; Type: CONSTRAINT; Schema: public; Owner: appuser
--

ALTER TABLE ONLY public.stub_job_results
    ADD CONSTRAINT stub_job_results_pkey PRIMARY KEY (job_id);


--
-- PostgreSQL database dump complete
--

\unrestrict B9jxCLacqQXdJwtauc6xLMTTyqzweZoih8cKcPtEiw6lZ7vGu7c3JEfBfwj3BDi

