# 档案项目 0.6.1 内网开发依赖

适用 Windows x64、带 Tcl/Tk 的 CPython 3.12.15。清单 archive-win312.txt 对应项目实际开发环境的 36 个包，另含 uv 0.12.24 和 Ruff 0.17.8。所有 wheel 按文件锁定 SHA-256。不要将这份清单合并到 Linux 或 Python 3.13 的通用采集任务中。

## 镜像管理员

解压后将 pypi-packages-archive-061-win312.tar.gz 和同名 .sha256 放在一起，在镜像站部署根目录执行下面的命令。该包包含本项目所需的全部 38 个 wheel，适合生产镜像与预览镜像内容不一致的情况。只需导入一次。它是通用 PyPI 包，使用命令行导入。网页的「更新管理」仅接收从本站申请清单生成的批次。

```bash
bash deploy/scripts/import-deps.sh /tmp/pypi-packages-archive-061-win312.tar.gz
```

## Windows 开发机

把项目源码、根目录 VERSION、app/models 下三个模型和项目自带的 .tools/python 一起带入内网。依赖包不含这些文件，不含真实档案或应用配置。保留 .tools/python/cpython-3.12.15-windows-x86_64-none 目录。使用一份没有 .venv 的新工作副本，避免旧虚拟环境引用原电脑的绝对路径。将 archive-win312.txt 复制到 app 目录。

下面的 PowerShell 命令在 app 目录运行。请将镜像地址换成门户给出的内网 PyPI 地址。若已有 uv 可直接使用。若没有 uv，先将附带的 wheel 压缩包解开到本地空目录，使用下文的纯离线方式。

```powershell
. .\dev_env.ps1
$env:UV_PYTHON_DOWNLOADS = 'never'
$env:UV_DEFAULT_INDEX = 'https://pypi.example.internal/simple/'
$python = '..\.tools\python\cpython-3.12.15-windows-x86_64-none\python.exe'
uv venv --python $python .venv
uv pip install --python .\.venv\Scripts\python.exe --require-hashes -r .\archive-win312.txt
```

### 无镜像连接时

将 ZIP 中的 tar.gz 也放入 app 目录。在干净的工作副本中执行以下替代步骤。启动用的 uv.exe 来自已校验的 uv wheel。执行前核对压缩包及 uv wheel 的哈希。

```powershell
. .\dev_env.ps1
$python = '..\.tools\python\cpython-3.12.15-windows-x86_64-none\python.exe'
New-Item -ItemType Directory -Path .\wheels
tar -xzf .\pypi-packages-archive-061-win312.tar.gz -C .\wheels
$uvWheel = '.\wheels\uv-0.12.24-py3-none-win_amd64.whl'
$hash = (Get-FileHash $uvWheel -Algorithm SHA256).Hash.ToLowerInvariant()
if ((Get-Content .\archive-win312.txt) -notcontains "uv==0.12.24 --hash=sha256:$hash") { throw 'uv checksum mismatch' }
& $python -m zipfile -e $uvWheel .\wheels\bootstrap
$uv = (Get-ChildItem .\wheels\bootstrap -Recurse -Filter uv.exe | Select-Object -First 1).FullName
& $uv --offline venv --python $python .venv
& $uv --offline pip install --python .\.venv\Scripts\python.exe --no-index --find-links .\wheels --require-hashes -r .\archive-win312.txt
```

## 验收和后续维护

```powershell
. .\dev_env.ps1
uv pip check --python .\.venv\Scripts\python.exe
python -c "import build, tkinter, onnxruntime as ort; print(ort.get_available_providers()); assert build.check_models()"
python -m pytest
ruff check --select F --exclude .venv,samples_synthetic,runs,build,dist,wheels .
```

- 应用的 DirectML 后端需要匹配的显卡和驱动，无法使用时应用回退到 CPU。远程模型功能另需配置内网模型服务。
- 0.6.1 的 requirements.txt 和 requirements.lock 仍指向 onnxruntime 1.32.0。按当前环境复现时使用本清单中的 onnxruntime-directml 1.24.4、sympy 1.14.0、mpmath 1.3.0。两个推理发行包共享 onnxruntime 导入名，避免在同一个虚拟环境混装。发布前应同步项目依赖声明、build.py 的许可收集名单和第三方组件许可说明。
- 本次对照本地镜像发现另需补充 numpy 2.4.6、pyclipper 1.4.0、PyYAML 6.0.5、shapely 2.2.0 的 cp312-win_amd64 文件。其余 31 个已有匹配文件。
- 后续新增依赖时，先在 Windows x64 Python 3.12 的干净环境中验证，再更新版本和 wheel 哈希。需要采集仅支持 Windows 的依赖时单独指定目标平台。
