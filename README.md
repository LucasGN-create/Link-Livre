# Link Livre — app local para Mac

App nativo para macOS com Apple Silicon. Cole um ou mais links, escolha Vídeo, Áudio ou Arquivo e clique em Baixar. O pacote do app já contém todas as ferramentas; não requer terminal, conta no ChatGPT, Homebrew ou serviço de conversão. Se um site pedir login, a opção Conectar conta permite escolher o navegador em que você já tem acesso.

Vídeo salva em MP4, áudio em MP3 e Arquivo preserva o arquivo direto. Há fila, progresso, cancelamento, nova tentativa, histórico local e escolha da pasta. Os arquivos existentes não são substituídos. A edição entregue foi verificada com downloads reais, extração de vídeo, conversão para MP3 e testes de fila/cancelamento.

A versão 2.3 verifica os codecs do vídeo salvo antes de concluir o download. Formatos como VP9 e AV1 são preparados para a pré-visualização e o QuickTime do Mac: H264/AAC para vídeo comum ou HEVC para alta resolução/10 bits/HDR, preservando dimensões, orientação e FPS. Vídeos já compatíveis permanecem sem recompressão. HEVC com identificação `hev1` recebe `hvc1` por remux. A conversão usa alta qualidade e pode aumentar o tamanho do arquivo; o bitrate mostrado na conclusão passa a refletir o arquivo preparado. A resolução máxima e o seletor continuam usando a fonte original. O modo Arquivo mantém os bytes originais.

A versão 2.2 consulta as qualidades ao colar um link. A maior resolução é o padrão, com dimensões, FPS e bitrate estimado quando o site fornece esses dados. O seletor permite escolher outra resolução disponível. O app preserva a resolução escolhida e não amplia o vídeo. Para vários links, usa a maior qualidade de cada um. O bitrate mostrado para áudio é o da fonte, antes da conversão para MP3.

Os links precisam ser compatíveis com o site e o extrator. Para conteúdo que exige conta, o usuário pode autorizar a leitura da sessão de Chrome, Firefox, Safari, Edge ou Brave. A escolha é salva localmente e pode ser desconectada pelo rodapé. Nenhum cookie é exportado para arquivo pelo app. Cookies são usados pelo yt-dlp somente após essa escolha; as conexões autenticadas respeitam os domínios dos cookies. Conteúdo indisponível para a conta, bloqueios do serviço e conteúdo com DRM continuam sujeitos às regras do próprio site. As conexões de download vão ao site do link e aos seus servidores de mídia. Não há analytics ou servidor do Link Livre. O funcionamento com cada site depende também de mudanças feitas pelo serviço.

A versão 2.1 distingue pedidos de login, verificações temporárias do site e falhas ao ler a sessão. Uma verificação temporária é repetida uma vez automaticamente. O erro antigo que recomendava sempre um link público foi removido.

A versão 2.4 usa primeiro a aceleração de vídeo do Mac (VideoToolbox) quando precisa converter. O perfil pede prioridade de velocidade, qualidade alta e uso do codificador por hardware: H.264 até 4K SDR ou HEVC acima de 4K, em 10 bits ou HDR. A conversão preserva a resolução e o FPS da fonte. O app confere os metadados e a prévia nativa; se o hardware recusar o formato ou perder dados essenciais de HDR/cor, repete uma única vez pelo processador. Cancelar ou fechar o app interrompe o trabalho sem iniciar essa alternativa. Vídeos já compatíveis continuam sem recompressão.

A versão 2.5 reconhece álbuns compartilhados do Google Fotos, inclusive links curtos. Consulta todas as páginas, mostra a quantidade de fotos e vídeos e oferece **Baixar tudo**. Em Vídeo e Arquivo, inclui as fotos como arquivos originais; em Áudio, extrai o áudio dos vídeos. Cada arquivo entra na fila e pode ser cancelado ou repetido individualmente. Links sem acesso e álbuns incompletos geram uma mensagem específica. O suporte usa o formato atual do compartilhamento público do Google e pode precisar de atualização se o serviço mudar.

## Compilar

macOS com Apple Silicon e Xcode Command Line Tools. Execute `./fetch-tools.sh` uma vez para obter as ferramentas com SHA256 verificado; depois `./build.sh '/caminho/Link Livre.app'`. O app compilado funciona de forma independente dessa pasta. O código foi compilado para macOS 13 ou posterior e verificado neste Mac com macOS 27.2.

## Testar

Compile `Sources/GooglePhotosAlbum.swift`, `Sources/Models.swift`, `Sources/MediaQuality.swift`, `Sources/VideoCompatibility.swift`, `Sources/DownloadManager.swift` e `Tests/main.swift` com `swiftc -swift-version 5 -framework AppKit -framework Combine -framework AVFoundation`, definindo um cache local de módulos se necessário. Execute o binário de testes com o caminho absoluto desta pasta. A execução precisa de acesso à rede local e permissão para os semáforos do executável do yt-dlp. A suíte usa somente arquivos gerados em `Tests/`, com sessão de navegador desativada.

Para verificar 4K e 8K, execute `./Tests/UHD/run.sh`. A suíte gera vídeos nativos de 3840 × 2160 e 7680 × 4320 com áudio, oferece as resoluções por HLS local e baixa pelo mesmo gerenciador do app. Verifica a resolução salva, a escolha automática, a seleção manual e a igualdade dos frames com a fonte. Os resultados ficam em `Tests/UHD/out/report.json` e `report.log`.

Para verificar a pré-visualização do Mac, execute `./Tests/Compatibility/run.sh`. A suíte verifica VP9 em retrato, rotação, H264 sem recompressão, HEVC/hvc1, áudio, preservação do modo Arquivo, cancelamento, fila e falhas de conversão. Também simula falhas do codificador por hardware, de metadados e da prévia para verificar a recuperação pelo processador, limitada a uma tentativa. A validação usa o decoder nativo AVFoundation, além dos metadados do arquivo.

Para verificar a aceleração real, execute `./Tests/Hardware/run.sh` com acesso aos serviços de vídeo do macOS. A suíte exige o codificador por hardware, mede a conversão em sequência com o perfil anterior por CPU e verifica 4K, 8K, 10 bits/HDR, áudio e prévia nativa. Sem o vídeo original do teste, gera um vídeo local para a comparação. Os resultados ficam em `../work/hardware-conversion/`; os tempos variam com o vídeo e a carga do Mac. Os testes usam arquivos curtos em 4K/8K para validar o formato, não para estimar o tempo de um vídeo longo.

Para testar a leitura de álbuns sem acessar contas ou conteúdo real, execute `./Tests/Albums/run.sh`.

## Fontes e licenças

`Resources/tool-versions.json` contém URLs, versões e hashes das ferramentas. As licenças e atribuições estão em `Resources/licenses/` e também dentro do app em `Contents/Resources/licenses/`. Os binários são mantidos como programas separados. O pacote usa assinatura local ad hoc, sem notarização para distribuição pública.
