# Fluidez no Linux (frame pacing / 60 Hz)

## Resumo

O app não está lento no Linux: ele está limitado a **60 FPS pelo próprio
Flutter**, mesmo com monitor de 100 Hz. Em 100 Hz, 60 FPS não divide o refresh
(3:2), então cada frame fica na tela 2 ou 3 refreshes alternadamente — é o
"stutter" ao arrastar a imagem no leitor e a sensação de "FPS menor que o
monitor". Build (UI) e raster ficam abaixo de 1 ms; sobra folga de GPU.

Medido nesta máquina (GTX 1650, NVIDIA 620.73.04, Hyprland/Wayland, LG FHD
1920x1080@100):

| Cenário | FPS | build p50 | raster p50 | intervalo de vsync p50 |
|---|--:|--:|--:|--:|
| `Transform` + imagem 2000x3000 animada | 59.8 | 0.20 ms | 0.34 ms | 16.67 ms |
| `PhotoViewGallery` + `customChild` com pan por frame | 59.8 | 0.24 ms | 0.35 ms | 16.67 ms |
| app real em repouso (`ACERVO_PERF_LOG=1`) | ~14 (só frames sob demanda) | 0.3 ms | 1.1 ms | — |

O `Display.refreshRate` reportado ao Dart é 100.0; o engine entrega frames a
16.67 ms. Ou seja: o Flutter sabe que o monitor é 100 Hz e mesmo assim agenda a
60 Hz.

## Causa raiz (upstream, não é código do app)

São dois limites independentes, ambos em 60:

1. **Engine**: o embedder GTK do Linux nunca instala
   `FlutterProjectArgs.vsync_callback`, então o engine usa
   `VsyncWaiterFallback`, cujo intervalo é literalmente `1.0 / 60.0`
   (`engine/src/flutter/shell/common/vsync_waiter_fallback.cc`). Não existe
   flag/ambiente para mudar isso.
2. **GTK3 / `gdk_cairo_draw_from_gl`**: é essa função que o
   `fl_compositor_opengl` do Flutter usa para apresentar o frame. Medido nesta
   máquina: um `GtkDrawingArea` desenhando com Cairo puro roda a 100.2 Hz; o
   mesmo widget desenhando via `gdk_cairo_draw_from_gl` roda a 58.6 Hz, e o
   frame clock da janela cai para 16667 us. Um `GtkGLArea` também roda a 60 Hz.
   Em X11 o resultado é 60 Hz nos dois casos.

Referências:

- flutter/flutter#191245 — tracking de frame pacing no Linux
- flutter/flutter#183703 — por que o GLArea do GTK3 fica em 60
- flutter/flutter#196776 — PR aberto que instala o vsync callback no embedder
  Linux usando o refresh do monitor (ainda **não mergeado** em 12/2026)
- flutter/flutter#195287 — subsurface Wayland desacoplado do paint do GTK
  (aprovado, aguardando segundo reviewer)

## O que foi testado e **não** resolve

- **Flutter 3.50.2 stable**: continua 59.7 FPS. O renderer
  `FlViewRendererSubsurface` (padrão no Wayland em 3.50) também não passa de
  60, porque o engine continua pedindo vsync a 60 Hz. Além disso o raster piorou
  (0.71 ms vs 0.34 ms do 3.44).
- **X11 (`GDK_BACKEND=x11`)**: 60 FPS e raster pior (1.37 ms).
- **Impeller**: não muda o pacing; o custo de raster já é irrisório.
- **Overlay Cairo na mesma janela**: não "ensina" o refresh ao GLArea; continua
  60 Hz.
- **Upgrade de Flutter**: nenhuma versão estável tem o fix completo; 3.50 ainda
  tem regressões de janela preta em NVIDIA em alguns setups.

## O que foi feito no app

- `lib/src/main.dart`: no desktop o orçamento do `ImageCache` sobe para 192 MiB
  (o default de 100 MiB expulsava páginas full-res ainda prestes a voltar).
- `lib/src/pages/read/layout/base/base_layout.dart`: no desktop as páginas
  decodificadas deixam de ser removidas do cache ao desmontar
  (`clearMemoryCacheWhenDispose: false`). Antes, cada página que saía da janela
  de preload era re-decodificada ao voltar — um hitch por página virada.
  Mobile mantém a evicção agressiva para não estourar memória.
- `lib/src/service/frame_perf_logger.dart`: telemetria opt-in. Rodando com
  `ACERVO_PERF_LOG=1`, o app grava a cada 10 s o p50/p95/p99 de UI e raster e
  quantos frames passaram de 10 ms (orçamento de 100 Hz) e 16.7 ms (60 Hz) no
  log normal do app (`~/.local/share/app.acervo.hc/logs/`). Sem a variável,
  custo zero.

Essas mudanças reduzem hitches de decodificação, mas **não** aumentam o teto de
60 FPS.

## Caminho para 100 FPS

Não existe mudança em Dart que resolva: precisa de um embedder que agende
frames no refresh do monitor e apresente fora do ciclo de paint do GTK3.

Opções, em ordem de custo/risco:

1. **Esperar o upstream** (#196776 + #195287) e então subir o Flutter. É a única
   solução sustentável; o `ACERVO_PERF_LOG=1` e o probe abaixo permitem validar
   a troca na hora.
2. **Engine patchado** (vsync callback + renderer subsurface) distribuído junto
   com o build. Tecnicamente possível, mas exige compilar o engine, casar
   exatamente a revisão do SDK e vira manutenção permanente. Não recomendado
   sem necessidade.
3. **Workaround de sistema**: para leitura, rodar o monitor a 60 Hz faz 60 FPS
   dividir o refresh exatamente (1:1) e o judder some — ao custo de 60 Hz no
   restante do sistema. VRR resolveria, mas o EDID deste monitor não anuncia
   adaptive sync.

## Como medir de novo

```bash
# build local de profile (precisa de um clang; neste repo o CI usa 3.44.8)
flutter build linux --profile -t lib/src/main.dart

# telemetria no build normal:
ACERVO_PERF_LOG=1 ./build/linux/x64/profile/bundle/acervo-hc
# depois:
grep '\[PERF\]' ~/.local/share/app.acervo.hc/logs/<mais-recente>.log
```

Um probe isolado (imagem grande + `PhotoViewGallery` animado, medindo
`FrameTiming`) foi usado para separar app de engine; ele mostrou que o custo do
app era ~0.35 ms de raster enquanto o intervalo de vsync ficava travado em
16.67 ms.
