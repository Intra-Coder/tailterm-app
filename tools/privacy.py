"""Audit exported files without printing matched data. Requires Pillow and Tesseract."""
from urllib.parse import unquote
import html,hashlib,io,ipaddress,json,os,re,subprocess,sys,zipfile
from pathlib import Path
from PIL import Image,ImageSequence

# Only exact upstream license files may include unattributed-looking email addresses.
licenses={
'2a0936d1bf210a741db7cade3e21399b39652275eb0a3accfc244f18ed448e88',
'b8c1e1a106612d6f35f9eaf9eda827ce046969d966d238472d67964e41d2ac98',
'e09827667e0bb3c808b2a463548ba814a5e6249b67353234d70c8dfc2bcc417d',
'5cba0cc0b60a659761e6c6a1a581e6fa64148aa6a3b118e89bcfcdbcf9a6fb8a'}
examples=set('100.100.1.2 100.101.102.103 100.127.255.255 100.70.0.1 100.70.0.2 100.80.0.4 100.90.20.1 100.99.98.97'.split())
examples.update('100.64.0.'+str(i) for i in [0,1,2,3,5,7,8,9,10,11,21,22])
examples.update('100.65.0.'+str(i) for i in [1,3,4,7,11,14,16,23,29])
network=ipaddress.ip_network('100.64.0.0/10')
tail6=ipaddress.ip_network("fd7a:115c:a1e0::/48")
samples6={int(tail6.network_address)+n for n in (0,1,7,9,0x101,0x103,0x104,0x105,0x107,0x10b,0x10e,0x110,0x117,0x11d)}
dns_samples=set("""-nas.outra 123 1234.lab 2024.exemplo box.example desk.lab pátio-mac.lab x acorn.t bad_name.exemplo box.123 desk example exemplo homelab.example homelab.exemplo joão-mac.lab lab mac.example name.example name.t name.tail0000 nas.exemplo nas.outra oficina.exemplo servidor.exemplo shared.lab shared.other""".split())
dns_samples.update("""2024.lab casa-mac.lab seed.lab tv.lab a.lab a_b aurora.exemplo aurora.outra aurora.outro b.lab bad.lab bad_name.lab bad_x.one barco.exemplo brisa.exemplo broken.lab c.lab casa.exemplo d.lab desk.other e.lab first.lab first.other joao-mac.lab mac.lab nas.a.x nas.a.y nas.b.x nas.c.z nas.one nas.two other.lab phone.lab sentinel.lab solo.gone solo.one""".split())
dns_samples.update(name+'.example' for name in 'acorn birch cedar clover dahlia elm frost hazel linden maple orchid pine reed spruce willow'.split())
rules={
'fingerprint':r'(?<![\w/])SHA256:[a-z0-9+/]{43}=?(?![a-z0-9+/=])|(?:MD5:)?(?:[0-9a-f]{2}:){15}[0-9a-f]{2}\b',
'mac':r'(?<![0-9a-f:])(?:[0-9a-f]{2}[:-]){5}[0-9a-f]{2}(?![0-9a-f:])',
'document':r'(?<!\d)(?:\d{3}\.\d{3}\.\d{3}-\d{2}|\d{2}\.\d{3}\.\d{3}/\d{4}-\d{2})(?!\d)',
'node-id':r'\bn[0-9a-z]{5,32}CNTRL\b|\b(?:node[_ -]?id|stable[_ -]?id)["\x27 :=]+[a-z0-9_-]{6,}',
'approval':r'\bhttps?://login\.tailscale\.com/(?:a|f|admin/machines(?:/approve)?)/[a-z0-9_-]{6,}',
'device':r'\b(?:team[_ -]?id|development_team|teamidentifier)["\x27 :=]+[a-z\d]{10}\b|\budid["\x27 :=]+[a-f0-9]{40}\b|\b[\da-f]{8}-[\da-f]{16}\b|(?-i:^[A-Z\d]{10}$)',
'mobile':r'(?<!\d)(?:\+55[ .-]?)?\(?\d{2}\)?[ .-]+9[ .-]+\d{4}[ .-]\d{4}(?!\d)',
'email':r'(?<![\w.+-])[\w.+-]+@[\w-]+(?:\.[\w-]+)*\.[a-z]{2,}\b',
'dns':r'(?<![\w-])(?:[\w-]+\.)+ts\.net\b',
'home':r'(?:[a-z]:)?[\\/](?:home|users|volumes)[\\/][\w.-]+(?:[\\/][\w.-]+)*',
'ip':r'(?<![\d])(?:\d{1,3}\.){3}\d{1,3}(?!\d)|(?<![a-f\d:])(?:[a-f\d]{0,4}:){2,7}[a-f\d]{0,4}(?![a-f\d:])',
'key':r'-----BEGIN (?:[A-Z0-9 ]+ )?PRIVATE KEY-----|(?:nodekey|privkey|machinekey|mkey|discokey):[a-z0-9+/=]{12,}|(?:ssh-(?:rsa|ed25519|dss)|ecdsa-sha2-\w+)\s+[a-z0-9+/=]{32,}',
'login':r'(?<![\w.+-])[\w.+-]+@[a-z][\w-]*(?![\w-]|\.[\w-])',
'assignment':r'(?m)^\s*(?:password|passwd|secret|api_key)\s*[:=]\s*[^\s"\x27]+',
'credential':r'(?:\b(?:npm_|glpat-|sk_live_|rk_live_|hf_)[\w-]{12,}|hooks\.slack\.com/services/[\w/-]+|aws_secret_access_key\s*[:=]\s*["\x27]?[\w+/=]{16,}|\b(?:password|passwd|secret|api_key)["\x27]?\s*[:=]\s*["\x27][^"\x27\r\n]+["\x27]|b3BlbnNzaC1rZXktdjE[A-Za-z0-9+/=]+|AAAA(?:C3Nz|B3Nz|E2Vj)[a-z0-9+/=]{32,})',
'token':r'(?:gh[pousr]_|github_pat_|sk-(?:proj-)?|tskey-\w+-|xox[baprs]-|(?-i:AKIA|ASIA|AIza))[a-z0-9_-]{16,}|(?:bearer\s+|(?:password|access_token|api[_-]?key|secret|token)["\x27]?\s*[:=]\s*["\x27]?)[\w+/=-]{16,}|eyJ[\w-]{10,}\.[\w-]+\.[\w-]+',
'phone':r'(?<!\w)(?:\+\d{1,3}[- .]?)?\(?\d{2,3}\)?[- .]?\d{3,5}[- .]\d{4}(?!\w)|(?<!\w)\+?\d{10,15}(?!\w)',
'host':r'\b[a-z0-9-]+\.(?:internal|corp|lan|local)\b',
'conversation':r'\b[\da-f]{8}-(?:[\da-f]{4}-){3}[\da-f]{12}\b|(?:chatgpt\.com/c/|conversation[_ -]?id["\x27 :=]+)[a-z0-9_-]{8,}',
}
rules={k:re.compile(v,re.I) for k,v in rules.items()}
def exempt(kind,x,path,digest):
    x=x.lower()
    if kind=='fingerprint':
        return x in {'sha256:'+'47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU'.lower(),'sha256:'+'RXm/ruZ0eTzRXKwi1AQEDynB0VgHQ2ac9KPSFdf/YnA'.lower()}
    if kind=='approval':
        if path.endswith('/CheckModeApprovalTest.kt') and x.endswith('/admin/machines/approve/abc123'):return True
        return x.rsplit('/',1)[1] in {'abcdef1234567890','0987654321fedcba','1234abcd','exemplo','s3cret','second'}
    if kind=='assignment' and path.endswith('/route_test.go') and x.strip()=='password'+ ' :=':return True
    if kind=='credential':
        if (Path(path).name,x) in {('Fixtures.swift','secret'+' = "text-sentinel"'),('InputTests.swift','secret'+' = "sentinel"'),('LifetimeTests.swift','secret'+' = "s3cret"')}:return True
        if path.endswith('/VncSessionTest.kt') and x in ('password'+' = "password"','password'+' = "none"'):return True
        if x.startswith('aaaa'):return exempt('key','ssh-ed25519 '+x,path,digest)
    if kind=='login':
        if path.startswith('.github/workflows/') and re.fullmatch(r'[\w.-]+@(?:[a-f0-9]{40}|sha256)',x):return True
        return (path.endswith(('.kt','.patch')) and x.startswith('return@')) or x in {'user@host','sources@jar','termlibversion@aar','22rana@obra'}
    if kind=='host':return x in {'sshcode.internal','android.internal','tailterm.local'}
    if kind=='dns':
        local={
            'ios/UITests/HomonymUITests.swift':{'farol.tail1234','nas.tail1234','nas.tail5678'},
            'ios/UITests/PreferenceFailureUITests.swift':{'123.exemplo','nas.tail1234','row-nas.tail1234'},
            'ios/UITests/WorkspaceWindowUITests.swift':{'nas.tail1234','row-nas.tail1234'},
            'ios/UITests/RemovalUITests.swift':{'mar.tail1234','nas.tail1234'},
            'ios/AppTests/ConnectionGalleryTests.swift':{'nas.tail1234'},
            'ios/AppTests/RecoveryScreenTests.swift':{'farol.tail1234','mar.tail1234','nas.tail1234','nas.tail5678'},
            'ios/App/MachineServices.swift':set('casa_nova.tail1234 farol.tail1234 mar.tail1234 nas.tail1234 porto.tail1234'.split()),
            'ios/Packages/Machines/Tests/MachinesTests/HomonymQuestionTests.swift':set('nas.tail1234 nas.tail5678 porto.tail1234 solo.tail1234 tail1234'.split()),
            'ios/Packages/Machines/Tests/MachinesTests/MachineRemovalTests.swift':{'a.t','b.t','c.t'},
            'ios/Packages/Machines/Tests/MachinesTests/MachineTextTests.swift':set('123.exemplo casa_nova.tail1234 cofre.tail1234 nas.tail1234 nas.tail5678 nas.tail_9 porto.tail1234 solo.tail1234 tail1234'.split()),
            'ios/AppTests/ListGalleryTests.swift':{'gaivota.exemplo'},
            'ios/Packages/Machines/Tests/MachinesTests/NamesTests.swift':{'nas.b.a','nas.b.d','nas.manual'},
            'ios/Packages/TailtermKit/Tests/DirectoryTests/IdentityTests.swift':set('bare.lab blank.lab key.lab noos.lab null.lab number.lab space.lab strange.lab twice.lab u200bdesk.lab'.split()),
        }
        return x[:-7] in dns_samples or x[:-7] in local.get(path,())
    if kind=='home':return x in {'/home/'+p for p in 'alex alex/a.txt alex/to docs docs/inner docs/nested locked missing note.txt notes notes.txt other photo.png pictures second.png transport'.split()}
    if kind=='email':
        return digest in licenses or x.endswith('@users.noreply.github.com') or x in {'a@example.com','owner@example.com','login.tailscale.com@evil.example','posix-rename@openssh.com','keepalive@openssh.com'} or x in {'user@login.tailscale.com','evil.example@login.tailscale.com','banco.com@outro.com'} or (path.endswith('.kt') and x in {'this'+'@remotesessioncontroller.key','this'+'@remotesessioncontroller.pointer','this'+'@sessionviewmodel.session'})
    if kind=='ip':
        try:a=ipaddress.ip_address(x)
        except ValueError:return True
        if x=='1.8.'+'4.7' and digest in {'5590990c82e097397517f275f430af4546e1c45cff408bde4255dad142479dcb','a0bf60ef0f83c5ed4d7a75d45838548b1f6873372dfac88f71804491898d138f'}:return True
        if a.version==6 and a.packed[11:13]==b'\xff\xfe':return False
        if a.version==6 and a in tail6:return int(a) in samples6
        if a.version==4 and a in network:
            suffix={
                'ios/UITests/HomonymUITests.swift':4,
                'ios/Packages/Machines/Tests/MachinesTests/HomonymQuestionTests.swift':6,
                'ios/Packages/Access/Tests/AccessTests/LifetimeTests.swift':97,
            }.get(path)
            return x in examples or (suffix is not None and x=='100.64.0.'+str(suffix))
        if x in ('100.63.255.255','100.128.0.0','100.128.0.1') and path.endswith(('AddressTests.swift','ManualTests.swift','tools/privacy.py')):return True
        return not a.is_global or a.is_multicast or (a.version==6 and a not in ipaddress.ip_network((1<<125,3)))
    if kind=='conversation':return bool(re.fullmatch(r'([1-4])\1{7}-\1{4}-4\1{3}-8\1{3}-\1{12}|00000000-0000-0000-0000-000000000001',x))
    if kind=='key' and digest=='2075449d3489f40c97bfe6098a8783d93d8b2aa81761b2b96c13056774297793':return True
    if kind=='key':return x in {'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4f'.lower(),'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIReinstalledKeyReinstalledKeyReinstalledKe'.lower()}
    if kind=='phone':
        # The terminal parser test deliberately rejects this zero-padded number.
        if (path=='ios/Packages/Shell/Tests/ShellTests/ReplyTests.swift' and x=='0'*12+'25'
                and digest=='484f68c30d00d42c7d54c0316f86bd4c49e72419154a46d5b86c56304b3ff706'):return True
        if digest in licenses:return True
        if path.endswith('/sftp.go') and x=='176'+'0'*7:return True
        if digest in {'5590990c82e097397517f275f430af4546e1c45cff408bde4255dad142479dcb','a0bf60ef0f83c5ed4d7a75d45838548b1f6873372dfac88f71804491898d138f'}:return True
        if x=='+'+'55'+'61'+'9'*9 and path.endswith('PreviewLinksTest.kt'):return True
        if path.endswith(('go.mod','go.sum')) and re.fullmatch(r'20[0-9]{12}',x):return True
        if path.endswith('test-ci.sh') and len(set(x.replace('-','')))==1:return True
        if path.endswith(('mutations.py','tools/privacy.py')) and x in ('00000000-0000','000000000001'):return True
        if path.endswith(('InputTests.swift','AdmissionTests.swift')) and re.fullmatch(r'050[01]000[0-3]0001',x):return True
        return x in ('0123456789','253402300800','9799919799')
    return False

def image_end(data,fmt):
    # Parse real terminators, not a byte search that could accept a second image.
    if fmt=='PNG':
        pos=8
        while pos+12<=len(data):
            size=int.from_bytes(data[pos:pos+4],'big')
            tag=data[pos+4:pos+8]
            pos+=size+12
            if tag==b'IEND' and size==0:return pos
    if fmt=='JPEG':
        pos=2
        while pos<len(data):
            if data[pos]!=255:raise ValueError()
            while data[pos]==255:pos+=1
            marker=data[pos];pos+=1
            if marker==217:return pos
            size=int.from_bytes(data[pos:pos+2],'big')
            if size<2:raise ValueError()
            pos+=size
            if marker==218:
                while True:
                    pos=data.index(b'\xff',pos)
                    if data[pos+1] not in (0,208,209,210,211,212,213,214,215):break
                    pos+=2
    if fmt=='GIF':
        pos=13
        def table_size(packed):return (6 << (packed&7)) if packed&128 else 0
        pos+=table_size(data[10])
        while pos<len(data):
            marker=data[pos];pos+=1
            if marker==59:return pos
            if marker==44:pos+=10+table_size(data[pos+8])
            elif marker==33:pos+=1
            else:raise ValueError()
            while data[pos]:pos+=1+data[pos]
            pos+=1
    if fmt=='WEBP':return 8+int.from_bytes(data[4:8],'little')
    if fmt=='BMP':return int.from_bytes(data[2:6],'little')
    raise ValueError('Unsupported image or missing terminator')

def scan(root,private=(),product=(),extra=(),metadata=(),strict=False):
    root=Path(root).resolve(strict=True)
    if not root.is_dir():raise ValueError()
    failed=set()
    def report(path,kind,line=0):
        record=(path,kind,line)
        if record not in failed:print(kind,hashlib.sha256(path.encode()).hexdigest()[:12],line)
        failed.add(record)
    def inspect(s,path,digest=''):
        if '%' in s or '\\' in s:
            decoded=unquote(re.sub(r'\\(?:u00|x)([0-9a-f]{2})',lambda m:chr(int(m[1],16)),s,flags=re.I))
            if decoded!=s:s+='\n'+decoded
        if private:
            lower=s.lower()
            if path=='.github/CODEOWNERS' and digest==product[-1]:lower=''

            for name in product[:-1]:lower=lower.replace(name,'')
            for k in private:
                pos=lower.find(k)
                if pos>=0:report(path,'private',lower.count('\n',0,pos)+1)
        for kind,rx in (*rules.items(),*extra):
            if kind=='fingerprint' and ':' not in s:continue
            if kind=='approval' and 'login.tailscale.com' not in s.lower():continue
            if kind in ('email','login') and '@' not in s:continue
            if kind=='dns' and '.ts.net' not in s.lower():continue
            if kind=='ip' and not (':' in s or '.' in s):continue
            for m in rx.finditer(s):
                if strict and kind=='email' and digest not in licenses and (path,digest) not in strict and not m[0].lower().endswith('@users.noreply.github.com'):report(path,kind)
                if not exempt(kind,m[0],path,digest):report(path,kind,s.count('\n',0,m.start())+1)
    def content(data,path,depth=0):
        digest=hashlib.sha256(data).hexdigest()
        binary=Path(path).suffix.lower() in ('.jar','.ttf','.jpg','.jpeg','.png','.gif','.webp','.tif','.tiff','.bmp')
        if not binary:inspect(data.decode('utf8','replace'),path,digest)
        elif Path(path).suffix.lower() not in ('.jar','.ttf'):
            for part in re.findall(rb'[ -~]{12,}',data):inspect(part.decode(),path,digest)
        if not binary and b'\0' in data:
            for part in re.findall(rb'(?:[ -~]\x00){5,}',data):inspect(part.decode('utf-16le'),path,digest)
        if path.lower().endswith('.json'):
            inspect(json.dumps(json.loads(data),ensure_ascii=False),path,digest)
        suffix=Path(path).suffix.lower()
        if suffix in ('.svg','.xml'):
            text=data.decode('utf-8')
            if '&#' in text or '<tspan' in text:inspect(html.unescape(re.sub(r'<[^>]+>','',text)),path,digest)
        if suffix in ('.jar','.ttf'):
            if digest not in {'621008afc4f5d59357fcf06ffa644dd5aade5e091bdc363742710445f73cdaf8','5590990c82e097397517f275f430af4546e1c45cff408bde4255dad142479dcb','a0bf60ef0f83c5ed4d7a75d45838548b1f6873372dfac88f71804491898d138f'}:report(path,'binary')
            return
        if suffix in ('.png','.jpeg','.jpg','.webp','.gif','.tif','.tiff','.bmp'):
            if zipfile.is_zipfile(io.BytesIO(data)) or b'%PDF-' in data:report(path,'format')
            with Image.open(io.BytesIO(data)) as im:
                if image_end(data,im.format)!=len(data):report(path,'trailing');return
                ex=im.getexif()
                if 271 in ex or 272 in ex:report(path,'device-metadata')
                if 34853 in ex:report(path,'GPS')
                info=dict(im.info)
                if isinstance(info.get('dpi'),tuple) and len(info['dpi'])==2 and all(isinstance(x,(int,float)) for x in info['dpi']):
                    del info['dpi']
                inspect(str(info)+str(dict(ex))+str(ex.get_ifd(34665)),path)
                for frame in ImageSequence.Iterator(im):
                    buf=io.BytesIO()
                    frame.convert('RGB').save(buf,'PNG')
                    result=subprocess.run(['tesseract','stdin','stdout','--psm','6'],input=buf.getvalue(),capture_output=True,check=True,timeout=45)
                    inspect(result.stdout.decode(),path)
            return
        if suffix not in {'.'+v for v in 'awk bat c gitignore go h java json kt kts md mod modulemap patch pro properties py sh sum svg swift toml tsv txt xml yml yaml'.split()} and Path(path).name not in {'gradlew','LICENSE','ORIGIN','SHA256SUMS','.gitignore','CODEOWNERS'}:
            report(path,'format')
        payload=data
        if path.endswith('/RemoteFilesTest.kt'):
            payload=payload.replace(b'"data:image/png;'+b'base64,AAAA"',b'""')
        if re.search(rb'(?:data\s*:\s*image/[^,]{1,60};\s*base64\s*,|iVBORw0KGgo[a-z0-9+/]{20,}|/9j/4AAQSkZJRg[a-z0-9+/]{16,}|^GIT binary patch$)',payload,re.I|re.M):
            report(path,'embedded')
        if (b'\x00' in data or data.lstrip().startswith(b'%PDF-') or data[4:8]==b'ftyp' or zipfile.is_zipfile(io.BytesIO(data))
            or (suffix in ('.svg','.xml','.md') and re.search(rb'(?:data\s*:[^,]{0,100};\s*base64|<image\b|<foreignObject\b)',data,re.I))):
            report(path,'format')
        try:data.decode("utf8")
        except UnicodeDecodeError:report(path,"format")
    for i,record in enumerate(metadata):inspect(record,'@metadata/'+str(i))
    count=0
    for p in root.rglob('*'):
        path=p.relative_to(root).as_posix()
        if path.split('/')[0]=='.git':
            if private:report(path,'history')
            continue
        inspect(path,path)
        try:
            if p.is_symlink():
                inspect(os.readlink(p),path)
                if not p.resolve(strict=True).is_relative_to(root):raise ValueError()
            elif p.is_file():
                count+=1
                content(p.read_bytes(),path)
            elif not p.is_dir():raise ValueError()
        except Exception as e:report(path,'unreadable-'+type(e).__name__)
    print('files',count,'findings',len(failed))
    return int(bool(failed) or not count)
if __name__=='__main__':sys.exit(scan(sys.argv[1]))
