# Gravações privadas e retenção confinada

02/12/2026. `StorageLayout.ensureFolders` é usado na inicialização, na troca da
pasta escolhida e antes de iniciar a câmera. A limpeza passa por `DiskQuota.scan`
tanto no timer do menu como no coordenador de gravação.

## Privacidade no disco

O app permitia escolher uma raiz compartilhada, mas criava Recordings, Snapshots e
Temp com o umask do processo (755 no Mac auditado). Outro usuário local com acesso
à raiz podia listar e ler os vídeos/JPEGs criados com permissões padrão.

As três subpastas agora nascem com 700 e a inicialização reaplica 700 às existentes,
sem apagar ou mover gravações. A raiz nova também nasce privada; uma raiz já
existente conserva suas permissões, inclusive se compartilhada ou escolhida por
link simbólico. Não se altera a pasta pessoal nem a pasta compartilhada inteira.

`mkdir` cria a subpasta privadamente; `open(O_DIRECTORY | O_NOFOLLOW)` e `fchmod`
operam pelo descritor, sem seguir um link e restringir a pasta de outra pessoa.
Falha de criação/permissão é propagada: o início da gravação para antes de abrir a
câmera. Links nas três subpastas não são uma forma suportada de redirecionar vídeos;
para mudar o destino, escolha a raiz nas Preferências.

Isto protege contra acesso normal de outras contas locais em diretórios POSIX.
Não é criptografia, defesa contra administrador ou contra processos da mesma conta;
ACLs concedidas explicitamente e compartilhamento de rede exigem revisão própria.

## Retenção

A regra existente de nomes próprios do app continua igual. No macOS auditado,
`contentsOfDirectory` já não atravessa subpastas que são links simbólicos: a hipótese
de exclusão externa foi descartada com teste antes de qualquer alteração em DiskQuota.
A cobertura adicionada mantém essa garantia e preserva o uso de uma raiz que seja link.

## Prova

- Três testes de permissões vistos vermelhos: pastas novas 755, pastas antigas 755,
  e links aceitos. Depois, privados com 700 e links recusados sem mudar o destino.
- Testes de disco preservam conteúdo existente, raiz compartilhada e raiz por link.
- `./check.sh`: suíte Swift completa, release build, smoke e validação do pacote.
- `Postigo --smoke` também verifica permissões e que a limpeza não apague a fixture
  externa por link; pode validar o binário baixado da release, sem câmera nem UI.
