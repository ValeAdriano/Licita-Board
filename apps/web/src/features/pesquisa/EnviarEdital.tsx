import { useState } from 'react'
import { chamar } from '../../api/cliente'
import { AreaTexto, Caixa, Campo, Legenda } from '../../ui'
import { cnpjValido } from '../acesso/cnpj'
import { ArquivoTerceiro } from '../juridico/ArquivoTerceiro'

const VAZIO = { cnpj: '', orgao: '', uf: '', municipio: '', numero: '', objeto: '', abertura: '', link: '', confirmo: false }

// Brasília não tem horário de verão desde 2019: o horário digitado vale como -03:00.
export const aberturaIso = (local: string): string => `${local}:00-03:00`

export function camposProntos(f: typeof VAZIO): boolean {
  return cnpjValido(f.cnpj) && f.orgao.trim().length >= 2 && /^[A-Z]{2}$/.test(f.uf) && f.municipio.trim().length >= 2 && f.numero.trim().length >= 1
    && f.objeto.trim().length >= 10 && /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}$/.test(f.abertura) && (!f.link.trim() || f.link.trim().startsWith('https://')) && f.confirmo
}

// Upload manual de edital (spec 04 §13): o PDF passa pelo upload seguro da Fase 03 e, liberado, vira edital público
// (todas as empresas veem, sem saber quem enviou). Os campos digitados não são conferidos: a tela do edital avisa.
export function EnviarEdital({ empresaId, aoEnviar }: { empresaId: string; aoEnviar: () => void }) {
  const [f, setF] = useState(VAZIO)
  const enviar = async (documentoId: string) => {
    await chamar('POST', `/empresas/${empresaId}/importacoes/arquivo`, {
      documentoId, cnpj: f.cnpj.trim(), orgao: f.orgao.trim(), uf: f.uf, municipio: f.municipio.trim(), numero: f.numero.trim(),
      objeto: f.objeto.trim(), abertura: aberturaIso(f.abertura), link: f.link.trim() || null,
    })
    setF(VAZIO)
    aoEnviar()
  }
  return (
    <div className="flex flex-col gap-4">
      <h2>Enviar o arquivo do edital</h2>
      <p className="text-sm text-tertiary [overflow-wrap:anywhere]">Para edital que não está no PNCP. Informe os dados abaixo e envie o PDF; a abertura entra na agenda como provisória até ser confirmada.</p>
      <Campo rotulo="CNPJ do órgão" value={f.cnpj} onChange={(v) => setF({ ...f, cnpj: v })} maxLength={20} erro={Boolean(f.cnpj) && !cnpjValido(f.cnpj)} dica={f.cnpj && !cnpjValido(f.cnpj) ? 'CNPJ inválido' : undefined} />
      <Campo rotulo="Nome do órgão" value={f.orgao} onChange={(v) => setF({ ...f, orgao: v })} maxLength={300} />
      <Campo rotulo="UF" value={f.uf} onChange={(v) => setF({ ...f, uf: v.toUpperCase().slice(0, 2) })} maxLength={2} />
      <Campo rotulo="Município" value={f.municipio} onChange={(v) => setF({ ...f, municipio: v })} maxLength={120} />
      <Campo rotulo="Número do edital" value={f.numero} onChange={(v) => setF({ ...f, numero: v })} maxLength={80} />
      <AreaTexto rotulo="Objeto" value={f.objeto} onChange={(v) => setF({ ...f, objeto: v })} rows={3} maxLength={20000} />
      <Campo rotulo="Abertura (horário de Brasília)" type="datetime-local" value={f.abertura} onChange={(v) => setF({ ...f, abertura: v })} />
      <Campo rotulo="Link oficial (opcional)" value={f.link} onChange={(v) => setF({ ...f, link: v })} maxLength={500} dica="Começa com https://" />
      <Caixa rotulo="Entendo que o edital e os dados ficam visíveis para todas as empresas da plataforma (sem mostrar quem enviou)" marcado={f.confirmo} onChange={(v) => setF({ ...f, confirmo: v })} />
      <Legenda>Envie só o edital público. Só PDF: antes de publicar, o sistema retira os dados internos do arquivo (autor, programa que gerou, autor de comentários).</Legenda>
      <ArquivoTerceiro empresaId={empresaId} tipos={['edital_manual']} descricao={`Edital ${f.numero.trim() || ''} ${f.orgao.trim()}`.trim()} rotuloBotao="Enviar edital" aceita={['.pdf']} rotuloArquivo="Arquivo do edital (PDF, até 25 MB)" legenda="O arquivo passa pelo antivírus antes de virar edital; o andamento aparece em Importações recentes."
        pronto={camposProntos(f)} aoLiberar={enviar} concluido="Pronto: o edital foi enviado e aparece em Importações recentes."
        semPermissao="Para enviar o arquivo é preciso a permissão de cadastrar documentos." />
    </div>
  )
}
