# 离线升级开发约定

新增或修改内网服务端升级包、增量补丁时，遵循 [ADR 0005](docs/adr/0005-executable-offline-updates.md)。默认交付可由 `python3 包名.zip` 直接运行的单文件 ZipApp，根目录放 `__main__.py`。保留 `verify`、`check`、`apply`、`rollback` 四个命令，无参数时只做 `check`。内网启动和校验仅使用 Python 标准库。

修改打包逻辑后运行 `python3 -m unittest discover -s tests -p test_zipapp.py`。新增升级包类型时同步增加入口测试。发布前用实际交付包在隔离部署上演练升级、重复执行和回滚。

纯数据归档沿用现有导入流程。不要把上传的依赖包、Skill 或项目 ZIP 当作程序运行。
