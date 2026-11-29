# WallpaperMachine para x86_64

[English](README.md) · [简体中文](README.zh-CN.md) · [한국어](README.ko.md) · Português

O WallpaperMachine reproduz no macOS papéis de parede animados de cena, vídeo e web do Wallpaper Engine. Esta versão da comunidade é baseada no [WallpaperMachine 1.17.0 da MMFoundation](https://github.com/MMFoundation/WallpaperMachine/releases/tag/v1.17.0).

**[Baixar WallpaperMachine 0.1.0 para x86_64](https://github.com/xnpty/WallpaperMachine/releases/download/v0.1.0/WallpaperMachine-0.1.0-x86_64.dmg)** · [Notas da versão e SHA-256](https://github.com/xnpty/WallpaperMachine/releases/tag/v0.1.0)

## Compatibilidade

| Hardware | Versão a instalar |
| --- | --- |
| Intel x86_64 | Esta versão exige **macOS 26 Tahoe**. Testamos a inicialização do app e a instalação do SteamCMD em Intel. |
| Hackintosh AMD x86_64 | Esta versão exige **macOS 26 Tahoe** e aceleração gráfica Metal funcionando. A compatibilidade com AMD ainda não foi verificada. |
| Apple silicon (M1 ou posterior) | Use a [versão oficial para Apple silicon](https://github.com/MMFoundation/WallpaperMachine/releases/tag/v1.17.0), compatível com macOS 15 Sequoia ou posterior. |

## Instalação

1. Abra o DMG e arraste o **WallpaperMachine** para **Aplicativos**.
2. Abra o WallpaperMachine na pasta Aplicativos. Esta versão tem assinatura local e não foi notarizada pela Apple. Se o macOS bloquear a primeira abertura, consulte [as instruções da Apple](https://support.apple.com/en-gb/guide/mac-help/mh40617/mac).
3. Para baixar papéis de parede do Workshop da Steam, siga as instruções do app e entre em uma conta Steam que tenha o Wallpaper Engine. Esta versão corrige o erro `Bad CPU type in executable` ao instalar o SteamCMD em x86_64.

Baixe futuras versões para x86_64 na [página de lançamentos deste fork](https://github.com/xnpty/WallpaperMachine/releases). As atualizações dentro do app estão desativadas nesta versão.

## O que dá para fazer

- Explore o Workshop da Steam sem entrar em uma conta ou importe seus próprios vídeos e imagens.
- Reproduza papéis de parede de cena, vídeo e web. A compatibilidade varia por papel de parede. Os de cena precisam de recursos compartilhados de uma instalação do Wallpaper Engine que você possui.
- Consulte o [guia de recursos do projeto original](https://github.com/MMFoundation/WallpaperMachine/blob/v1.17.0/README.md#the-app) para saber mais sobre telas, listas de reprodução e outros recursos.

![Biblioteca e painel de detalhes do WallpaperMachine em modo escuro, do projeto original](https://github.com/user-attachments/assets/9526d41a-4764-4df9-a678-22d75982a7fd)

## Código-fonte e créditos

O [guia de compilação para x86_64](https://github.com/xnpty/WallpaperMachine/blob/v0.1.0/docs/intel-build.md) explica como recompilar esta versão. A pasta **Source** do DMG inclui o código-fonte correspondente, as dependências, as instruções de compilação e as licenças.

O WallpaperMachine é desenvolvido pela [MMFoundation e seus colaboradores](https://github.com/MMFoundation/WallpaperMachine). O app segue a [GNU GPL somente na versão 3](LICENSE). Os componentes de terceiros mantêm suas próprias licenças. Consulte [LICENSING.md](LICENSING.md) e os [agradecimentos do projeto original](https://github.com/MMFoundation/WallpaperMachine/blob/v1.17.0/README.md).

<details>
<summary>Apoiadores do projeto original</summary>

<!-- supporters:start: written by scripts/update_sponsors.py from the website's thank-you wall; edits here are overwritten -->
<p align="center">
  <a href="https://www.wallpapermachine.app/#sponsors"><img src="https://www.wallpapermachine.app/sponsors/wall?v=830aa3344e7e" width="100%" alt="WallpaperMachine Priority Support members: xwei12, umitsurumi, ReinforceZwei, hahagei2580, 你识认我, Yanami, LettuceWeng, Slikk878, 我懶得想, ZhuLegend, Muchacho Lindo, pardo, backtosq1. 13 Priority Support members on the wall. 7 more stay private."></a>
</p>
<!-- supporters:end -->

</details>
