#!/usr/bin/env python3
"""Barreras: nada personal sale de este equipo ni acaba dentro de un paquete publicado.

La lista de textos prohibidos (una expresión regular por línea) vive fuera del repositorio,
en ~/.config/dovexa/prohibido.txt. Sin esa lista todo queda bloqueado.

Uso: revisa.py pre-commit | commit-msg ARCHIVO | pre-push REMOTO URL
     revisa.py arbol                (archivos del proyecto, antes de subir)
     revisa.py paquete ARCHIVO...   (AAB o APK compilado)
"""
import gzip, io, os, re, subprocess, sys, zipfile

LISTA = os.path.expanduser('~/.config/dovexa/prohibido.txt')
CORREO = re.compile(r'^(plegasense@gmail\.com|[0-9]+\+plegasense@users\.noreply\.github\.com)$')
CLAVE = re.compile(r'(^|/)(claves/|key\.properties$|[^/]*\.(jks|keystore|p12|pfx|pem)$)', re.I)
# Carpeta personal de cualquier usuario. /Users/Shared es la ruta neutra de compilación.
RUTA = r'/(Users|home)/(?!Shared\b|runner\b)[A-Za-z0-9._-]+/'
CERO = '0' * 40


def falla(motivo):
    sys.exit('BLOQUEADO: ' + motivo)


def patrones():
    try:
        with open(LISTA, encoding='utf-8') as f:
            lineas = [x.strip() for x in f]
    except OSError:
        falla('no puedo leer la lista de textos prohibidos (%s)' % LISTA)
    lineas = [x for x in lineas if x and not x.startswith('#')]
    if not lineas:
        falla('la lista de textos prohibidos está vacía')
    return [re.compile(x, re.I) for x in lineas + [RUTA]]


def partes(nombre, datos, nivel=0):
    """El archivo y, si es un comprimido, lo que lleva dentro."""
    yield nombre, datos
    if nivel > 2:
        return
    if datos[:4] == b'PK\x03\x04':
        try:
            with zipfile.ZipFile(io.BytesIO(datos)) as z:
                for i in z.infolist():
                    yield from partes(nombre + '!' + i.filename, z.read(i), nivel + 1)
        except (zipfile.BadZipFile, RuntimeError, NotImplementedError) as e:
            falla('no puedo revisar el comprimido %s (%s)' % (nombre, e))
    elif datos[:2] == b'\x1f\x8b':
        try:
            yield from partes(nombre + '!gz', gzip.decompress(datos), nivel + 1)
        except (OSError, EOFError) as e:
            falla('no puedo revisar el comprimido %s (%s)' % (nombre, e))


def busca(lista, donde, texto):
    for p in lista:
        if p.search(texto):
            print('  %s: coincide con «%s»' % (donde, p.pattern), file=sys.stderr)
            return True
    return False


def revisa_datos(lista, nombre, datos):
    """Nombre y contenido; sirve igual para binarios (texto ASCII, UTF-8 o UTF-16)."""
    mal = busca(lista, 'nombre ' + nombre, nombre)
    for n, d in partes(nombre, datos):
        if n != nombre:
            mal |= busca(lista, 'nombre ' + n, n)
        t = d.decode('utf-8', 'replace')
        if b'\0' in d:
            t += '\n' + d.replace(b'\0', b'').decode('utf-8', 'replace')
        mal |= busca(lista, n, t)
    return mal


def git(*args):
    r = subprocess.run(['git', *args], capture_output=True)
    if r.returncode:
        falla('git %s ha fallado' % args[0])
    return r.stdout


def identidad(nombre, correo):
    if nombre != 'plegasense':
        falla("autor '%s' (debe ser plegasense). Ejecuta: git config user.name plegasense" % nombre)
    if not CORREO.match(correo):
        falla("correo '%s' no permitido. Ejecuta: git config user.email plegasense@gmail.com" % correo)


def revisa_archivo(lista, ruta, objeto):
    if CLAVE.search(ruta):
        falla('clave de firma: ' + ruta)
    return revisa_datos(lista, ruta, git('cat-file', 'blob', objeto))


def cambios(salida):
    """(ruta, objeto) de la salida «--raw -z» de diff o diff-tree."""
    campos = salida.split(b'\0')
    i = 0
    while i + 1 < len(campos):
        if not campos[i].startswith(b':'):
            i += 1
            continue
        _, modo, _, objeto, estado = campos[i].split()[:5]
        ruta = campos[i + 1].decode('utf-8', 'replace')
        i += 2
        if estado[:1] != b'D' and modo != b'160000':
            yield ruta, objeto.decode()


def pre_commit(lista):
    for var in ('GIT_AUTHOR_IDENT', 'GIT_COMMITTER_IDENT'):
        m = re.match(r'(.*) <(.*)>', git('var', var).decode())
        identidad(m[1], m[2])
    mal = False
    for ruta, objeto in cambios(git('diff', '--cached', '--raw', '-z', '--no-abbrev', '--no-renames')):
        mal |= revisa_archivo(lista, ruta, objeto)
    return mal


def pre_push(lista, remoto):
    mal, vistos = False, set()
    for linea in sys.stdin.read().splitlines():
        _, local, rama, _ = linea.split()
        if local == CERO:
            continue
        mal |= busca(lista, 'nombre de rama o etiqueta', rama)
        if git('cat-file', '-t', local).strip() == b'tag':
            t = git('cat-file', 'tag', local).decode('utf-8', 'replace')
            m = re.search(r'^tagger (.*) <(.*)>', t, re.M)
            if m:
                identidad(m[1], m[2])
            mal |= busca(lista, 'etiqueta ' + rama, t)
        for c in git('rev-list', local, '--not', '--remotes=' + remoto).decode().split():
            d = git('log', '-1', '--format=%an%x00%ae%x00%cn%x00%ce%x00%B', c).decode('utf-8', 'replace')
            an, ae, cn, ce, mensaje = d.split('\0', 4)
            identidad(an, ae)
            identidad(cn, ce)
            mal |= busca(lista, 'mensaje de %s' % c[:8], mensaje)
            raw = git('diff-tree', '-r', '-m', '--root', '--no-commit-id', '--raw', '-z', '--no-abbrev',
                      '--no-renames', c)
            for ruta, objeto in cambios(raw):
                if (ruta, objeto) not in vistos:
                    vistos.add((ruta, objeto))
                    mal |= revisa_archivo(lista, ruta, objeto)
    return mal


def main():
    modo, resto = sys.argv[1], sys.argv[2:]
    lista = patrones()
    if modo == 'pre-commit':
        mal = pre_commit(lista)
    elif modo == 'commit-msg':
        with open(resto[0], encoding='utf-8', errors='replace') as f:
            texto = ''.join(x for x in f if not x.startswith('#'))
        mal = busca(lista, 'mensaje del commit', texto)
    elif modo == 'pre-push':
        mal = pre_push(lista, resto[0])
    elif modo == 'arbol':
        mal = False
        for ruta in git('ls-files', '-co', '--exclude-standard', '-z').decode().split('\0'):
            if ruta and os.path.isfile(ruta):
                if CLAVE.search(ruta):
                    falla('clave de firma: ' + ruta)
                with open(ruta, 'rb') as f:
                    mal |= revisa_datos(lista, ruta, f.read())
    elif modo == 'paquete' and resto:
        mal = False
        for archivo in resto:
            with open(archivo, 'rb') as f:
                datos = f.read()
            if not zipfile.is_zipfile(io.BytesIO(datos)):
                falla('%s no es un AAB ni un APK' % archivo)
            # Del nombre en disco no se mira nada: solo viaja lo de dentro.
            for n, d in partes('paquete', datos):
                if n == 'paquete':
                    continue
                t = d.decode('utf-8', 'replace') + '\n' + d.replace(b'\0', b'').decode('utf-8', 'replace')
                mal |= busca(lista, n, n) or busca(lista, n, t)
    else:
        falla('modo desconocido')
    if mal:
        falla('hay texto personal o una ruta de este equipo (detalle arriba)')


if __name__ == '__main__':
    main()
