# 无间梦境 · 私有反推服务器

兼容 iOS 1.8.0 和 1.9.0，推荐 Ubuntu 24.04 LTS 或 Debian 12，2 核 CPU、8 GB 内存，预留至少 4 GB 磁盘。默认使用一个 CPU 推理会话，后台加载约 467 MB 的 WD SwinV2 v3 模型，一次推理一张图。无需 NovelAI Key、显卡或公网 Web 端口。

## 首次安装

在你自己的服务器终端运行：

```bash
git clone https://github.com/m6gg822zcw-cpu/wujiemeng.git
cd wujiemeng
sudo bash server/deploy/install.sh
```

安装器将服务放在 /opt/wujiemeng-inference，以独立低权限用户运行并随系统启动。重复执行会保留口令和模型缓存。配置文件是 /etc/wujiemeng-inference.env，权限为 600。首次启动从 https://hf-mirror.com 下载固定 revision 的模型和标签表；如需切换镜像，修改配置中的 HF_ENDPOINT 后运行 `sudo systemctl restart wujiemeng-inference`。下载失败时查看 `sudo journalctl -u wujiemeng-inference.service -n 50`。在服务器控制台用 `sudo cat /etc/wujiemeng-inference.env` 查看服务口令，只把它填入自己设备的 App。

## iOS 1.9.0 · 并行反推与测图对比

在原来的标准安装目录运行以下命令。保留设备配对、服务口令、已下载的 WD 与 Camie 权重。首次切换会安装 CPU 版 llama-cpp-python 并校验三份模型文件。三份权重共约 2.54 GB，已有 Camie 的主机通常再下载约 1.75 GB。建议为缓存和安装预留 4 GB 以上可用磁盘。

```bash
cd ~/wujiemeng && git pull --ff-only && sudo bash server/deploy/switch-model.sh camie-v2+kaloscope-v2+tipo
```

测试会用项目自带的封面验证提示词、原图与自身对照，以及同图去色后的对比。安装完成后在「连接与参数 → 私有反推服务器」刷新。Camie v2 与 Kaloscope 2.0 应显示「反推使用中」，下方显示 TIPO-500M 就绪。TIPO 是 GGUF 文本模型，单独显示在说明中。原来的 WD 可保留为「已下载」。若只使用 App 的视觉主模型，可执行 `sudo bash server/deploy/switch-model.sh camie-v2+kaloscope-v2` 跳过 TIPO。要恢复之前的 WD14 组合，执行 `sudo bash server/deploy/switch-model.sh wd14-v2+camie-v2`。

### 从参考图到配方

1. 在工坊选择参考图。私有服务器将同一张图并行交给 [Camie Tagger v2](https://huggingface.co/Camais03/camie-tagger-v2) 和 [Kaloscope 2.0](https://huggingface.co/heathcliff01/Kaloscope2.0)。每个 ONNX 会话使用一个 CPU 推理线程。前者处理画面、服装、角色，后者用 [ONNX 转换版](https://huggingface.co/DraconicDragon/Kaloscope-onnx/tree/main/v2.0) 的分类结果取前三位风格候选。类别表按实际模型输出核验，跳过无效或未知类别。分类得分低时仍列出候选供核对，暂不分配权重。起始权重仅供试验。
2. 「服务器反推」使用本地 [TIPO-500M](https://huggingface.co/KBlueLeaf/TIPO-500M) 时，点「反推这张参考图」可直接复制完整 NAI 正向串，或另存可编辑配方。TIPO 接收已识别标签。只有画师分数通过初筛时才附加前三位画师并开放加权草案，其他情况只提供主体词。服务器保留主体事实，只接受有画面证据的补充。提示词仍可能有误，建议核对。模型使用请查看各自许可。
3. 要精修光影、负面词和权重，在「私有反推服务器」打开自动反推，选择「App 主模型看图精修」并保存，从工坊发起配方分析。App 会把原图和服务器候选送到设置的视觉主模型，使用本机保存的凭据。选择 TIPO 后仍可让主模型辅助。主模型需要支持图片和工具调用。

### 测图后

勾选「每次测图后与原图对比」时，手动与自动测图均先保存到画廊，再由 App 将当前参考图和测图发到已配对的私有服务。保留参考图至流程结束。两个模型分别评估两张图，重复输入可复用已保存的特征分数。对比报告列出原图前三位画师分数的变化、测图前三位画师、标签偏差和全图亮度、对比度、饱和度及边缘强度差值。主题和构图变化也会影响这些指标。对比失败会在画廊显示原因，不会重新提交生图。

「单张测图后由主模型调整权重」开启且有画师与主模型凭据时，每次手动测图成功对比后，额外向主模型发送两张图和报告，可能产生 API 费用。每位画师单次最多调整 0.30。改动另存新版本，不自动生图。自动测图时把报告返回现有工具循环，让主模型结合图像继续调整。两个开关在原有自动反推已开启时默认开启，可单独关闭。

### 反推报告与缓存兼容性

接口版本保持为 1。旧版服务仍可与新版 App 配合，升级服务后可额外比较第四名边界和完整模型组合版本。

- Camie 与 Kaloscope 组合模式保留 `artists` 和 `artist_candidates`。新增 `draft_eligible` 表示能否提供加权草案。第三名低于 `artist_threshold`（默认 0.10），或前四名中相邻分数差小于 0.005 时，返回 `false`。此时不提供可选的 `weight`，`artist_prompt` 为空，`pipeline.prompt` 只保留画面词。初筛规则未经有标注样本校准，仍需独立样图验证。
- `visual_delta` 保持百分制差值，`regional_delta` 保持原始比例。比较接口新增 `regional_delta_points`，给出局部百分制差值。客户端优先显示该值，连接旧服务时对原始局部差值乘 100。
- `/health` 与 `/api/predict` 新增 `profile_revision`，覆盖使用中的内容模型、画师模型和可选 TIPO。自动反推启用后，App 复用报告前只请求健康信息核对版本。候选数量、区域深度按已请求范围判定，标签数量、分数阈值、目标底模、连接和提示词整理方式必须一致。自动反推关闭时不会为补齐候选上传图片。

### 接口与维护

- `POST /api/predict?refiner=tipo` 返回 `pipeline.prompt`、`pipeline.scene`、`artists` 和 `groups`。传 `refiner=vlm` 可跳过语言模型，在 App 中精修。精修模式返回候选串，App 工坊负责最终成文。
- `POST /api/compare` 使用原来的 Bearer 认证与通道，multipart 字段为 `reference` 和 `generated`。单张最多 8 MB、2,000 万像素。HTTPS 反代须允许整个表单大小（建议 17 MB）。服务不持久化原图和测图，分数缓存按模型和输入哈希分开。
- 新版保留原有 127.0.0.1:8765 监听和 SSH 配对。切换会短暂重启服务。若主机不支持本地 TIPO 的预编译依赖，选择仅视觉模型的命令仍可使用主模型精修与测图对比。

## 定期清理反推缓存

在已部署的仓库根目录执行 `sudo bash server/deploy/install-cache-cleanup.sh`。安装时先清理一次，此后每天北京时间 04:00 执行，关机错过的任务会在下次开机后补跑。使用 `systemctl list-timers wujiemeng-cache-cleanup.timer` 查看下次时间，使用 `sudo journalctl -u wujiemeng-cache-cleanup.service -n 10` 查看删除数与保留数。

清理任务以 wujie-infer 身份从标准路径 scores.sqlite3 中删除上次使用超过 48 小时的分数记录。保留 128 条的写入上限，SQLite 可复用释放的页，数据库文件大小可能不变。模型、标签表、配方和凭据不受影响。TIPO 内存缓存最多 32 项，由进程自动淘汰。任务无须重启反推服务。需要停用时执行 `sudo systemctl disable --now wujiemeng-cache-cleanup.timer`。

## 旧版组合 · WD14 V2 和画师识别

在标准安装的服务器运行以下命令。使用现有的 SSH 配对与服务口令，iOS 1.8.0 可直接使用。

```bash
cd ~/wujiemeng && git pull --ff-only && sudo bash server/deploy/switch-model.sh wd14-v2+camie-v2
```

组合模式只下载选定的两套权重和标签表，合计约 1.25 GB。切换脚本先核对新增权重的 SHA-256，再更新反推代码并短暂重启。它会用仓库自带封面在本机测试反推和缓存。预下载失败不改变服务；重启或自检失败会尝试还原之前的代码和配置。已有模型文件不会删除。若安装位置、服务名或代码经过本地修改，先核对差异，脚本会更新标准安装目录下的 app.py、tagger.py 和 composer.py。

进入 App「连接与参数 → 私有反推服务器 → 刷新服务器模型」，检查两个模型都显示「反推使用中」。工坊的「服务器反推 → 画风相近的画师」会显示画师标签和模型得分。画师标签分数表示模型给出的候选强度，不能证明图片作者或精确复原画师混合比例。

| WUJIE_MODEL 选项 | 用途 |
| --- | --- |
| `wd14-v2+camie-v2` | WD14 SwinV2 输出画面、角色；Camie V2 独立计算画师分数 |
| `camie-v2` | 只加载 Camie，同时输出画面、角色、画师候选，适合减少内存占用 |
| `wd14-v2` | 仅 WD 1.4 SwinV2 V2 |
| `wd14-vit-v2`、`wd14-convnext-v2`、`wd14-convnextv2-v2`、`wd14-moat-v2` | WD 1.4 V2 其他架构，也可在末尾加 `+camie-v2` |
| `wd-v3` | 恢复原默认模型，也能搭配 `+camie-v2` |

把切换命令末尾的参数替换为表中选项即可。恢复原模型时运行 `sudo bash server/deploy/switch-model.sh wd-v3`。仅组合模式同时常驻两个 CPU 会话，仍按单个工作线程串行推理。推理结果按各自的模型版本分开缓存。首次安装仍默认使用 WD V3。

实测 [WD 1.4 SwinV2 V2](https://huggingface.co/SmilingWolf/wd-v1-4-swinv2-tagger-v2) 的 9,083 个标签不含画师分类。[Camie Tagger V2](https://huggingface.co/Camais03/camie-tagger-v2) 的 70,527 个标签中有 7,007 个画师标签。模型使用请查看各仓库的许可说明。接口的 `artist_threshold` 默认 0.10，`artist_top_k` 默认 5（1 至 15），与画面标签独立。没有画师候选达到阈值时沿用本地画风匹配，并单独标明来源。服务不把分级标签或画师名混入画面提示词。

## 在手机读取 ONNX 模型

已安装过 1.7 服务的主机在原仓库目录执行以下命令。更新时会短暂重启反推服务，保留现有设备配对、服务口令和缓存。

```bash
cd ~/wujiemeng && git pull --ff-only && sudo bash server/deploy/install.sh
```

打开「连接与参数 → 私有反推服务器」。已保存连接会自动读取，也可点「读取服务器模型」或「刷新服务器模型」。工坊中的「服务器反推」也有入口。旧服务仅报告当前配置的模型。

App 通过原有认证通道请求 `GET /health?inventory=true`。前一项或两项来自当前反推服务，只有显示「反推使用中」时才表示模型已加载。输入尺寸、标签数和运行后端来自实际会话。其他项目仅表示服务器磁盘中的权重文件，识别同目录的 selected_tags.csv、labels.csv、labels.json 或 Camie 专用元数据。清单不做模型切换或兼容性验证。

默认读取 /var/lib/wujiemeng-inference/models 下的 ONNX 文件。若已有其他模型，可在 /etc/wujiemeng-inference.env 中单独添加一行 `WUJIE_ONNX_DIR=/srv/onnx`，将路径换为服务账号 wujie-infer 可读取的模型目录，执行 `sudo systemctl restart wujiemeng-inference` 后在手机刷新。服务受 ProtectHome 限制，建议将模型放在 /srv 下的专用目录。最多遍历 8 层，显示 100 项，忽略空文件和指向目录外的链接。刷新只读取清单，无需上传图片。

## iPhone 配对

1. 在「连接与参数 → 私有反推服务器」选「App 内 SSH 隧道」，点「生成或复制本机 SSH 公钥」。
2. 在服务器的工程目录运行以下命令，粘贴该公钥后按回车。配对脚本为专用账号启用固定目标转发，先检查 sshd 有效配置再重载。保持现有管理员会话打开。

```bash
sudo bash server/deploy/pair-device.sh add
```

3. 在 App 填入服务器 SSH 主机、现有 SSH 端口、用户 `wujie-tunnel`、控制台显示的主机指纹及服务口令。服务器配置了多把主机密钥时，使用客户端协商到的那一把（优先试 Ed25519；只使用控制台列出的指纹）。点「测试私有连接」，出现「模型已就绪」后点「保存连接」。配对密钥、口令及 Access 设备凭据按用途存放在本机 Keychain。
4. 工坊选图后点「服务器反推」。可调 Top-K 和分数阈值、加减 NAI 权重、复制标签或画师串。完成一次手动反推后，同图的独立配方分析会读取该报告。打开自动调用后，独立反推和多图蒸馏会先向服务器取相应图片的标签，再由已有模型按当前 NAI 底模检索画师。单独使用服务器反推不会调用 NAI 生图。
5. 撤销设备时运行 `sudo bash server/deploy/pair-device.sh remove` 并输入同一公钥。已建立的连接关闭后，撤销对新连接生效。若 SSH 另有 AllowUsers 或云安全组限制，须确认专用用户名和你的设备可访问既有 SSH 入口。

## 已有 HTTPS 反代

在反代机将已认证的 HTTPS 根域名转发至回环的 8765 端口，跨主机时请用私有网络或隧道。如果使用 Cloudflare Tunnel，在 Access 为整个应用创建策略，设备令牌使用 Service Auth，启用 Protect with Access 并核对应用的 audience，再将该 hostname 的服务设为 `http://127.0.0.1:8765`。App 中选「HTTPS 反代」，填写 HTTPS 根地址、服务口令，以及 Access 使用的 Client ID/Secret。更换地址需为新地址配置凭据。入口域名可被发现，未授权请求由 Access 拦截，源站的 8765 端口仅在本机监听。SSH 模式只借用既有 SSH 服务。

桌面网页可通过你已配对的桌面 SSH 私钥访问，例如：
```bash
ssh -N -L 127.0.0.1:18765:127.0.0.1:8765 wujie-tunnel@你的主机
```
浏览器打开 http://127.0.0.1:18765 ，输入服务口令。网页支持拖拽、粘贴、阈值筛选、生成权重及复制。

## 推理与复查

WD 模型输出普通标签和角色；分级标签不进入提示词。单独运行 WD 时，相似画师来自本地带来源的资料匹配，适配性由原有 App 的法典检索复核，同一画师不能据此认定为原作者。没有充分画风特征时，画师列表为空。上传的 JPG/PNG/WebP 最大 8 MB、2000 万像素。缓存只保存与模型、标签表、预处理版本和图片哈希绑定的分数向量，最多 128 条分数记录，调阈值和数量复用同一次推理。

在服务器的可信终端中：
```bash
export WUJIE_TOKEN="$(sudo sed -n 's/^WUJIE_TOKEN=//p' /etc/wujiemeng-inference.env)"
curl -fsS -H "Authorization: Bearer $WUJIE_TOKEN" http://127.0.0.1:8765/health
curl -fsS -H "Authorization: Bearer $WUJIE_TOKEN" -F "file=@App/Assets.xcassets/PainterCover.imageset/cover.jpg" 'http://127.0.0.1:8765/api/predict?top_k=10&threshold=0.35&target_nai_model=nai-diffusion-5-full'
python3 server/deploy/check-live.py App/Assets.xcassets/PainterCover.imageset/cover.jpg
ss -ltn | grep ':8765'
unset WUJIE_TOKEN
```

开发模式在 server 目录新建 Python 虚拟环境，安装 requirements.txt，设置随机 WUJIE_TOKEN，再运行 `HF_ENDPOINT=https://hf-mirror.com python -m tagger` 测试镜像下载，`uvicorn app:app --host 127.0.0.1 --port 8765 --workers 1` 启动。请求支持 multipart 的 file 或原始图像体，top_k、threshold、target_nai_model 为 URL 查询参数。/health 的 status 可为 loading、ready 或 error；口令不符返回 401，图片或参数无效返回 422，队列满返回 429，模型尚未就绪返回 503。
