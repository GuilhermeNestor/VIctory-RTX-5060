# VIctory RTX 5060 — auditoria inicial e experimento V0.1

Data: 26/11/2026. Alvo: RTX 5060 8 GB, i5-8600 6C/6T, 16 GB DDR4, Windows/D3D12.

## Base preservada e escopo

Fork: https://github.com/GuilhermeNestor/VIctory-RTX-5060

Base solicitada: `Belobug/VIctory-Belobug-AMD`, branch `a-publier`,
commit `4eb6cfdf9e61cb112f1f811344ec0dd309eddd6c`. A branch `a-publier`
foi preservada; alterações em `rtx5060/v0.1`. Histórico e créditos mantidos.
O original citado pelo README é `Marvisak/VIctory`, consultado em
`63bcca43c6a00a758510398fa43096ce7e4f7df0`. Belobug já é uma derivação
substancial: não deve ser chamado de original sem alterações.

Esta é uma auditoria estática inicial dos subsistemas e caminhos relevantes,
não uma revisão exaustiva de cada linha, prova de ausência de vazamentos ou
benchmark na máquina alvo. Nenhum jogo, chave ou cache do usuário foi usado.
Afirmações de FPS dos READMEs de terceiros não são medições nossas.

## Mapa do código

Caminhos abaixo relativos ao repositório. O código x86-64 do título roda
nativamente; o runtime implementa APIs do console e trata instruções que
não existem no host. Não há tradução geral de todas as instruções da CPU.

| Sistema | Arquivos / pontos de entrada | Observação |
|---|---|---|
| CLI / execução | `apps/victory/src/main.rs`, `run.rs`; `victory-loader` | Preparação, mapeamento PE, TLS, resolução de imports e execução |
| APIs / RAM do título | `crates/victory-hle/src/modules/xmem.rs`: `XMemVirtualAlloc`, `XMemAlloc`, `XMemFree` | Endereçamento virtual e memória física simulada; commit não é igual a RAM residente |
| Streaming | `crates/victory-hle/src/modules/dstorage.rs`; `victory-formats` | Leitura, descompressão e escrita em memória do título |
| Shaders | `crates/victory-shader/src/ir.rs`: `build`; `structure.rs`, `resource.rs`, `emit/lower.rs`, `emit/bitcode.rs` | Programa nativo RDNA → IR/SSA → controle de lanes/recursos → DXIL |
| Compatibilidade Wave32 | `crates/victory-shader/src/emit/wave.rs`, `wave64_tests.rs`, `lower.rs` | Wave64 exige preservar comunicação entre lanes; não basta mudar um tamanho |
| Cache de shaders | `crates/victory-gpu/src/shader_cache.rs`: `host_shader`, `cached_by`, `precompile`, `counts`; `build.rs` | Fingerprint do tradutor/configuração e cache persistente; já sobrevive a alterações não relacionadas |
| Pipelines | `crates/victory-gpu/src/pipeline/make.rs`: `Pending::make`, `workers`, `worker_count`; `pipeline/host.rs`: `HostPipeline::new` | Compilação em workers, prioridades e limites de espera; passes podem ser perdidos se pipeline não ficar pronto |
| Cache de PSO | `pipeline/library.rs`: `pipeline`, `save`, `note_time`; `pipeline/known.rs`; `apps/victory/src/warm.rs` | Biblioteca persistente e warm-up já existem; dependem do dispositivo/driver/fingerprint |
| Descritores | `crates/victory-gpu/src/descriptor.rs`: `begin_sync_heaps`, `sync_heaps`; `descriptor/host.rs` | Espelhamento e sincronização; tabela só deve expor recurso pronto |
| VRAM / admissão | `host.rs`: `Host::video_memory`, `query_video_memory_groups`; `resource.rs`: `room`, `texture_floor_bytes`, `over_cap` | DXGI real já implementado; piso de texturas e limites por orçamento, não só VRAM nominal |
| RAM sob pressão | `residency.rs`: `refresh`, `admit_texture_pass`, `allow_staging_growth`, `prefetch_limit` | Opt-in `VICTORY_RESIDENCY=1`; histerese e reserva de commit |
| Pools | `pool.rs`: `room`, `Pool::reclaim`, `Pool::take_ripe`, `texture`, `staging` | Blocos de 64 MiB; ownership e período de descanso antes de reutilizar |
| Texturas / transferências | `draw.rs`: `heap_textures`; `texture.rs`; `texture/ahead.rs`: `claim`, `Worker::copy`; `host/upq.rs` | Fila de slots, detiling, staging, copy queue e fences; a fila ahead tem limite em bytes |
| Mipmaps | `resource.rs`: `over_cap`; `tiles.rs`; `descriptor/host.rs` | Já há caminho de limitação adaptativa; revisar acesso explícito a mip e size queries antes de mudanças |
| CPU ↔ GPU | `host.rs`, `shadow.rs`, `host/send.rs`, `host/card_steps.rs`, `land.rs`, `fence.rs`, `queue.rs` | Espelhos, uploads, copy-back e ordenação; espera CPU não mede duração de shader |
| Instruções AMD / traps | `crates/victory-loader/src/console_insn_decode.rs`, `console_insn.rs`: `emulate`, `sites::count`; `crash.rs` | CLZERO, RDPRU, MONITORX/MWAITX, EXTRQ/INSERTQ; patches de waits/CLZERO já existem |
| Threads | `list/thin.rs`: `start`; `pipeline/make.rs`: `worker_count`; `land.rs`, `shadow.rs`, `cores.rs` | Thin: 8 por padrão; pipelines: 2/3 dos processadores, com workers adicionais de tela. Há outros pools: contar o total antes de ajustar |
| Series S / X | `console.rs`: `Console::title_memory`, `set`; CLI `--console` | S anuncia 7.776 MiB; X 10 GiB + 3,5 GiB. São valores do modelo de console, não limites de consumo total no PC |
| FSR / saída | `apps/victory/src/fsr_4k.rs`, `host`/composição; `scripts/play.ps1` | Ponte FidelityFX existente; seleção depende do SDK/dispositivo. Não habilitada no teste inicial |
| Diagnóstico existente | `host.rs`: `Meter::frame`, `ram_sample`, `card_clock_line`; `copystat.rs`, `timeline.rs`, `host/stamps.rs`; `console_insn.rs::sites` | FPS, cópias, fila, drops, memória, traps e timeline; alguns dados são aproximados ou amostrados assincronamente |

## Evidências e hipóteses para este PC

1. **Memória ociosa excessiva é uma oportunidade concreta:** `pool.rs`
   mantém até 64 blocos vazios de 64 MiB (4 GiB) quando `keep_freed` está
   ativo e uso DXGI abaixo de 85%. Não significa que 4 GiB estejam sempre
   alocados. Pools de staging têm outro teto, de oito blocos (512 MiB).
2. **Pressão de RAM/commit é plausível:** existem espelhos, staging e
   memória do título simultaneamente. `residency` já restringe crescimento;
   medir working set, commit e orçamento DXGI antes de mudar os limites.
3. **Concorrência merece teste isolado:** oito workers thin, compilação e
   workers do título competem por seis threads de hardware. Não foi provado
   que reduzir workers melhora FPS. O experimento atual não os altera.
4. **GPU ociosa não prova um problema de driver:** preparação, detiling,
   page faults, pipelines pendentes e waits podem impedir novas submissões.
   Correlacionar as linhas de preparação/cópia e fila com a amostra NVIDIA.
5. **Renderização permanece incompleta:** o README da base relata flicker,
   iluminação incorreta e texturas tardias. Há drops por pipelines ausentes,
   limites de espera e caminhos de compatibilidade específicos de builds.
   Uma janela 3D não é comprovação de renderização correta.
6. **Não há otimização Blackwell validada aqui:** nenhuma mudança de Wave32,
   instruções de GPU, AVX2 ou remoção de efeitos foi introduzida.

## Comparação dos projetos consultados

Todos estavam acessíveis e foram clonados para inspeção. Sem cherry-picks
nesta V0.1; mudanças novas são pequenas e independentes.

| Projeto / commit | Implementação observada | Candidato / decisão |
|---|---|---|
| LNX-victory `c04e6159c1452a24afa73e205a52b31bf0e9d24a` | `resource.rs::skip_mips` usa texturas reservadas e clamps; `emit/lower.rs` permite `VICTORY_LDS_REGION_RACE` | Estudar mips preservando dimensão/subrecursos. Não importar race: o código admite leitura anterior da outra metade da wave |
| kelvaroq `e062a82e04853bbcae281d166980e0a9b65c975a` | Estrutura distinta, módulo `native/kelvaroq-render`, patches nativos, `residency.rs::mapped_block_bytes` e pools | Avaliar batching de consultas de páginas com testes sintéticos; não aplicar série inteira de patches em uma base divergente |
| victory-nvidia-8gb `c09a44e97df4170ef0caa8cc236f7cb46fd1ce90` | `resource.rs::drop_levels`, alterações nos views/cópias; waits Intel em `console_insn.rs` e `fence.rs` | Drops mudam dimensões visíveis e omitem cópias incompatíveis: risco semântico. Waits precisam de provas contra wakeups perdidos e comparação com patches já existentes |
| mangrove `8c7bb85813ab9c62d1249a7d53e115778e5e7771` | `pool_asserts.rs` substitui interrupções em alocadores por caminho de retorno nulo; ajustes de budget/logs | Não importar bypass de falhas nem silenciar avisos. Reproduzir causa antes de um workaround |
| neptune-dolberth-nvidia-8gb `99b231fae9392f50643e27b9a8f01319bc1c11e5` | `placement.rs`: slabs 2/4 MiB e trim; `turbo.rs`: pool persistente, hash AVX2 e passagem unsafe de closures | Slabs menores são candidato posterior. Pool unsafe exige auditoria de lifetime/pânico/reentrância. Comentários e README divergem de constantes em alguns pontos |

Os manifests consultados usam GPL-3.0-or-later e os projetos contêm GPLv3.
Isso não substitui uma auditoria de cada arquivo/dependência numa importação.
**Exceção herdada:** a base já inclui `bcpack-tables.bin`, excluído da licença
pelo próprio `docs/asset-policy.md`. Nenhum novo binário ou dado proprietário
foi adicionado. A procedência/licença dessa tabela precisa ser esclarecida
antes de afirmar que toda a árvore herdada é exclusivamente GPL. Não foi
reescrito o histórico nem removido um requisito de funcionamento.

## Alterações V0.1

- `frame_stats.rs`: até 4.096 intervalos por janela, média/mediana/p95/p99/máximo,
  memória limitada, contagem explícita de amostras omitidas. Percentis nearest-rank;
  mediana interpolada para quantidade par. Primeiro present não gera intervalo.
- `host.rs`: coleta somente presents aceitos (S_OK), publica estatísticas e
  amostras estruturadas de DXGI/RAM, contadores de cache, pipelines e slots.
- `residency.rs`: conta E_OUTOFMEMORY nos caminhos que chamam `allocation_error`.
- `pool.rs`: `VICTORY_POOL_SPARE_MIB=256` limita a quatro blocos vazios. Unset
  mantém upstream; valores inválidos geram aviso; arredonda para baixo em
  blocos de 64 MiB. Não expulsa texturas vivas nem antecipa o descanso de peças.
  Também reduz spares de staging quando a política de residency usa esse limite.
- Workflow: compila base e experimental em Windows e testa estatísticas/pool.
- `scripts/rtx5060-test.ps1`: coleta logs e GPU via nvidia-smi, restaura o
  ambiente ao terminar e mantém erros visíveis. Um teste altera apenas o teto
  do pool; não usa o launcher agressivo de outros forks.

**Efeito demonstrável no teste do pool:** de 64 blocos vazios para quatro,
sem liberar um bloco parcialmente vivo ou com peças descansando. Isso reduz
um teto em 3,75 GiB; não é uma medição de economia real nem promessa de FPS.
Pode aumentar realocações quando houver bastante memória livre. Compare A/B.

## Como interpretar os dados

| Pedido | Fonte / limite |
|---|---|
| FPS, média, mediana, p95/p99 | `victory_gpu::metrics`, presents aceitos; não mede scanout nem GPU exclusivamente |
| GPU % | `gpu.csv` de nvidia-smi: dispositivo inteiro, amostragem de 1 s; indisponível se comando falhar. Não converter tempo de wait em GPU % |
| VRAM e orçamento | `DXGI memory sample`, grupos local/não local, bytes, por processo |
| RAM e commit | `host memory sample`, working set, PagefileUsage, RAM disponível, reserva de commit disponível e limite. Não confundir commit com arquivo de paginação ocupado |
| Shaders/cache | Hits/misses cumulativos existentes; taxa = hits/(hits+misses), indefinida quando ambos zero. Miss não é prova de tradução bem-sucedida |
| PSO | `pipeline/library.rs::note_time` e timeline de `Pending::make`; `pipelines_pending` mede fila. Tempo inclui trabalho do caminho de criação, não só compilador |
| Texturas | Fila em slots de descritores, não número único de texturas. Linhas existentes distinguem memória do título não mapeada e falta de espaço; `texture_slots_waiting` sozinho não é exclusivamente VRAM |
| Draws/preparação/transferências | Linhas existentes `ms/frame`, `preparing`, `copies`, `textures`, copy-back e `copystat`; tempos de workers podem se sobrepor |
| Falhas de alocação | `allocation_oom_observed`: apenas E_OUTOFMEMORY encaminhados ao módulo, não captura todo malloc/Rust abort/erro do título |
| CPU emulada | Diagnóstico `console_insn::sites`: tipos e locais mais ativos, tabela limitada; não profiling completo de todas as instruções |

As amostras de recursos são obtidas na thread de logging e não atomicamente
no instante do present. Elas não atribuem causalidade a um frame específico.
Ainda falta uma exportação unificada e temporalmente correlacionada de todas
as métricas; preserve o log completo. Não alegar diagnóstico completo por CSV.

## Teste no Windows

Requisitos: Rust fixado pelo projeto, ferramentas MSVC C++/Windows SDK,
driver NVIDIA e arquivos de teste autorizados fora do repositório.

```powershell
git clone https://github.com/GuilhermeNestor/VIctory-RTX-5060.git
cd VIctory-RTX-5060
git switch rtx5060/v0.1
cargo build --locked --profile diag -p victory --features diagnostics
cargo test --locked -p victory-gpu --features diagnostics frame_stats::
cargo test --locked -p victory-gpu --features diagnostics pool::tests:: -- --test-threads=1
Copy-Item victory.example.toml victory.toml
# Edite victory.toml: arquivos e caches devem ficar fora do repositório.
.\scripts\rtx5060-test.ps1 -Exe 'D:\TesteAutorizado\teste.exe' -UpstreamPool
.\scripts\rtx5060-test.ps1 -Exe 'D:\TesteAutorizado\teste.exe'
```

Feche a aplicação normalmente após cada teste. Use a mesma cena/câmera,
resolução e duração (ex.: 120 s depois de estabilizar o carregamento), três
execuções de cada modo, alternando a ordem. Cache frio e quente são testes
separados: compare ambos os modos com cache quente primeiro. Não copie caches
entre drivers incompatíveis. O script usa Series S em ambos; para comparar
Series X, use `-Console series-x` nos dois, em outro par de testes.

Logs em `%LOCALAPPDATA%\victory\diagnostics\<data>-<modo>`:
`runtime.log`, `stdout.log`, `gpu.csv`, `gpu-errors.txt`, `settings.txt`,
`run.txt` (hash do executável e exit code). Compartilhe esses logs e descreva
cena, defeitos visuais e tempo até crash. Revise caminhos pessoais antes de
publicar. Não envie dumps, executáveis, shaders, saves ou texturas.

Para comparação binária original, use o artifact baseline do workflow ou:

```powershell
git worktree add ..\victory-baseline 4eb6cfdf9e61cb112f1f811344ec0dd309eddd6c
Push-Location ..\victory-baseline
cargo build --locked --profile diag -p victory --features diagnostics
Pop-Location
.\scripts\rtx5060-test.ps1 -Exe 'D:\TesteAutorizado\teste.exe' -UpstreamPool -Binary '..\victory-baseline\target\diag\victory.exe'
```

A base original não tem os novos percentis. O A/B com o mesmo binário
experimental, com e sem cap, isola melhor o efeito do pool.

## Verificações e limites do ambiente

- Rust 1.98.1 instalado neste ambiente Linux.
- Build nativo Linux da base: falha em referências Windows do loader.
- Testes de `victory-gpu` em Linux: há testes herdados dependentes de Windows.
- Check Windows normal: BLAKE3 requer `ml64.exe`, ausente em Linux.
- Check Windows usando `--features blake3/pure`: base limpa aprovada;
  experimental `--workspace --all-targets --all-features` aprovado.
  A feature pure é somente uma alternativa para checagem local; não altera
  manifests nem as builds MSVC do workflow.
- Dois testes isolados de `frame_stats` executados e aprovados em Linux.
- Suíte portátil: core 13 aprovados; formats 41 aprovados e 5 ignorados;
  PE 32 aprovados e 4 falhas porque os testes tentam ler o próprio binário
  Linux ELF como PE (`Unknown file magic`). Não são falhas ocultadas.
- Clippy Windows, todos os alvos/features, com BLAKE3 pure e `-D warnings`: aprovado.
- Pipeline/cache: 7 testes aprovados; tradutor: 210 aprovados, 2 ignorados;
  xtask: 9 aprovados. Política de arquivos aprovada.
- Build experimental Windows/MSVC no Actions: compilação aprovada; resultados
  completos de regressão e artefatos vinculados no workflow do commit.
- Nenhuma execução D3D12/RTX 5060 ou medição antes/depois foi feita aqui.
  Compilação não garante que uma cena 3D renderize corretamente.

Próximo critério: estabilidade e fidelidade na mesma cena, fila convergindo,
sem OOM, menor commit/VRAM e sem piora de p95/p99. Só então testar um ajuste
por vez (residency, workers, mip policy, caches); 10/15/30 FPS continuam metas,
não resultados previstos.
