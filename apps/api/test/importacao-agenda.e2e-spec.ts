import type { INestApplication } from '@nestjs/common';
import request from 'supertest';
import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import { admin, cnpjFicticio, contarJobs, criarEmpresa, criarUsuario, ipNovo, SENHA, servidor, subirApp, totpDaUri, vincular } from './apoio.js';

// Importação da planilha da agenda (RF-05.13): fluxo pela API e A x B de cada rota. O worker é simulado por SQL.
describe('importação da planilha da agenda', () => {
  let app: INestApplication;
  const http = () => request.agent(servidor(app)).set('X-Forwarded-For', ipNovo());
  const bearer = (t: string) => ({ Authorization: `Bearer ${t}` });
  async function entrar(email: string): Promise<string> {
    const login = await http().post('/auth/login').send({ email, senha: SENHA, plataforma: 'ios' }).expect(200);
    const t0 = (login.body as { token: string }).token;
    const cad = await http().post('/auth/mfa/cadastrar').set(bearer(t0)).send({ senha: SENHA }).expect(200);
    const conf = await http().post('/auth/mfa/confirmar').set(bearer(t0)).send({ codigo: totpDaUri((cad.body as { uri: string }).uri) }).expect(200);
    return (conf.body as { token: string }).token;
  }
  const doc = async (empresa: string, status = 'liberado') => {
    const id = (await admin.query<{ id: string }>(
      `insert into priv.documentos (empresa_id, tipo_id, descricao, sem_vencimento)
       select $1, id, 'Agenda', true from pub.tipos_documento where slug = 'agenda_planilha' returning id`, [empresa])).rows[0]?.id ?? '';
    await admin.query(`insert into priv.documento_versoes (empresa_id, documento_id, versao, arquivo_chave, nome_original, status_arquivo)
      values ($1, $2, 1, $3, 'agenda.xlsx', $4)`, [empresa, id, `k-${crypto.randomUUID()}`, status]);
    return id;
  };

  let empA: string; let empB: string; let a: string; let b: string; let leitor: string; let editalId: string; let imp: string;
  const url = (e: string, resto = '') => `/empresas/${e}/agenda/importacoes${resto}`;

  beforeAll(async () => {
    app = await subirApp();
    empA = await criarEmpresa('Planilha A'); empB = await criarEmpresa('Planilha B');
    const [eA, eB, eL] = await Promise.all([criarUsuario('pl-a'), criarUsuario('pl-b'), criarUsuario('pl-l')]);
    await vincular(eA, empA); await vincular(eB, empB);
    await vincular(eL, empA, 'OPERADOR', ['agenda:visualizar', 'editais:visualizar']);
    [a, b, leitor] = await Promise.all([entrar(eA), entrar(eB), entrar(eL)]);
    editalId = (await admin.query<{ id: string }>(
      `with o as (insert into pub.orgaos (cnpj, razao_social, uf) values ($1, 'Órgão Planilha', 'PR') returning id)
       insert into pub.editais (fonte_id, id_externo, orgao_id, numero_edital, objeto, hash_conteudo)
       select f.id, $2, o.id, '12/2026', 'Objeto da planilha', repeat('e', 64) from o, ops.fontes f where f.slug = 'pncp' returning id`,
      [cnpjFicticio(), `PLA-${crypto.randomUUID()}`])).rows[0]?.id ?? '';
  });
  afterAll(async () => { await app.close(); });

  it('pede a importação só com arquivo próprio e liberado', async () => {
    const [docA, docB, preso] = await Promise.all([doc(empA), doc(empB), doc(empA, 'quarentena')]);
    await http().post(url(empA)).set(bearer(leitor)).send({ documentoId: docA }).expect(404);
    await http().post(url(empA)).set(bearer(b)).send({ documentoId: docA }).expect(404);
    await http().post(url(empB)).set(bearer(b)).send({ documentoId: docA }).expect(404);
    await http().post(url(empA)).set(bearer(a)).send({ documentoId: docB }).expect(404);
    await http().post(url(empA)).set(bearer(a)).send({ documentoId: preso }).expect(400);
    imp = ((await http().post(url(empA)).set(bearer(a)).send({ documentoId: docA }).expect(202)).body as { id: string }).id;
    expect(await contarJobs('ler_importacao_agenda', [empA, empB])).toBe(1);
  });

  it('mapeia, mostra a prévia e só grava na confirmação', async () => {
    const mapa = { orgao: 0, numero_edital: 1 };
    await http().post(url(empA, `/${imp}/mapeamento`)).set(bearer(a)).send({ mapeamento: mapa }).expect(400); // o worker ainda não leu
    await admin.query(`update priv.importacoes_agenda set status = 'lida', aba = 'Agenda', colunas = '["Órgão","Edital","Cor"]', mapeamento = '{"orgao":0}' where id = $1`, [imp]);
    await admin.query(`insert into priv.importacao_agenda_linhas (empresa_id, importacao_id, linha, dados)
      select $1, $2, n, jsonb_build_array('Órgão Planilha', n || '/2026', '=1+1') from generate_series(2, 4) n`, [empA, imp]);
    const lida = (await http().get(url(empA, `/${imp}`)).set(bearer(a)).expect(200)).body as { colunas: string[]; amostra: string[][]; mapeamento: object };
    expect(lida.colunas).toEqual(['Órgão', 'Edital', 'Cor']);
    expect(lida.amostra[0]).toEqual(['Órgão Planilha', '2/2026', '=1+1']);
    await http().post(url(empA, `/${imp}/mapeamento`)).set(bearer(a)).send({ mapeamento: { numero_edital: 1 } }).expect(400);
    await http().post(url(empA, `/${imp}/mapeamento`)).set(bearer(a)).send({ mapeamento: { orgao: '0' } }).expect(400);
    await http().post(url(empA, `/${imp}/mapeamento`)).set(bearer(a)).send({ mapeamento: mapa }).expect(202);
    expect(await contarJobs('previa_importacao_agenda', [empA, empB])).toBe(1);
    await http().post(url(empA, `/${imp}/confirmar`)).set(bearer(a)).send({ mapeamento: mapa }).expect(400); // prévia ainda não pronta

    await admin.query(`update priv.importacao_agenda_linhas set resultado = case linha when 2 then 'nova' else 'inconsistente' end, valores = '{"portal":"Portal X"}',
      edital_id = case linha when 2 then $2::uuid end, motivos = case linha when 2 then '{}'::text[] else '{edital não encontrado}'::text[] end where importacao_id = $1`, [imp, editalId]);
    await admin.query(`update priv.importacoes_agenda set status = 'previa' where id = $1`, [imp]);
    const ruins = (await http().get(url(empA, `/${imp}/linhas?resultado=inconsistente&limite=1`)).set(bearer(a)).expect(200)).body as { linha: number; motivos: string[] }[];
    expect(ruins).toHaveLength(1);
    expect(ruins[0]).toMatchObject({ linha: 3, motivos: ['edital não encontrado'] });
    expect((await http().get(url(empA, `/${imp}/linhas?depois=3`)).set(bearer(a)).expect(200)).body).toHaveLength(1);
    await http().get(url(empA, `/${imp}/linhas?resultado=outra`)).set(bearer(a)).expect(400);
    // quem só vê a agenda não lê a planilha: ela pode ter custo e margem
    for (const r of ['', `/${imp}`, `/${imp}/linhas`, `/${imp}/relatorio.csv`]) await http().get(url(empA, r)).set(bearer(leitor)).expect(404);

    await http().post(url(empA, `/${imp}/confirmar`)).set(bearer(leitor)).send({ mapeamento: mapa }).expect(404);
    await http().post(url(empA, `/${imp}/confirmar`)).set(bearer(a)).send({ mapeamento: { link_pncp: 0 } }).expect(400); // prévia que mudou
    const resumo = (await http().post(url(empA, `/${imp}/confirmar`)).set(bearer(a)).send({ mapeamento: mapa }).expect(200)).body as object;
    expect(resumo).toEqual({ lidas: 3, novas: 0, importadas: 1, duplicadas: 0, inconsistentes: 2 });
    await http().post(url(empA, `/${imp}/confirmar`)).set(bearer(a)).send({ mapeamento: mapa }).expect(400);
    expect((await admin.query('select portal from priv.acompanhamentos where empresa_id = $1 and edital_id = $2', [empA, editalId])).rows).toEqual([{ portal: 'Portal X' }]);
    const csv = await http().get(url(empA, `/${imp}/relatorio.csv`)).set(bearer(a)).expect(200);
    expect(csv.headers['content-type']).toContain('text/csv');
    expect(csv.text).toContain(`2;Importada;;12/2026;Órgão Planilha;2/2026;'=1+1`);
  });

  it('B não lê nem mexe na importação de A, pela empresa de A nem pela própria', async () => {
    const antes = (await admin.query('select status, mapeamento, updated_at from priv.importacoes_agenda where id = $1', [imp])).rows;
    const inexistente = crypto.randomUUID();
    for (const [empresa, id] of [[empA, imp], [empB, imp], [empB, inexistente]] as const) {
      for (const r of ['', '/linhas', '/relatorio.csv']) await http().get(url(empresa, `/${id}${r}`)).set(bearer(b)).expect(404);
      await http().post(url(empresa, `/${id}/mapeamento`)).set(bearer(b)).send({ mapeamento: { link_pncp: 0 } }).expect(404);
      await http().post(url(empresa, `/${id}/confirmar`)).set(bearer(b)).send({ mapeamento: { orgao: 0, numero_edital: 1 } }).expect(404);
    }
    await http().get(url(empA)).set(bearer(b)).expect(404);
    expect((await http().get(url(empB)).set(bearer(b)).expect(200)).body).toEqual([]);
    expect(((await http().get(url(empA)).set(bearer(a)).expect(200)).body as { id: string }[]).map((x) => x.id)).toEqual([imp]);
    expect((await admin.query('select status, mapeamento, updated_at from priv.importacoes_agenda where id = $1', [imp])).rows).toEqual(antes);
  });
});
