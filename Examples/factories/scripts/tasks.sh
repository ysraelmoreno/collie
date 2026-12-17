#!/bin/sh
input=$(cat)
op=$(printf '%s' "$input" | sed -n 's/.*"op":"\([a-z]*\)".*/\1/p')
case "$op" in
  discover)
    printf '%s\n' '{"statuses":["open","doing","done","failed"],"labels":["docs"],"fields":[],"capabilities":["claim","report","close"]}'
    ;;
  list)
    printf '%s\n' '[{"id":"T-1","title":"Corrigir o link quebrado do README","body":"O link para a licença no README aponta para uma página que não existe.","author":"maintainer-a","labels":["docs"],"version":"1"},{"id":"T-2","title":"Explicar a instalação em dois passos","body":"Acrescentar à seção Instalar os dois comandos necessários.","author":"maintainer-a","labels":["docs"],"version":"1"}]'
    ;;
esac
