---
name: megamoe-ep32-preflight
description: 先只读核对 Ascend950 双机 EP32 环境，等待用户确认节点和机时后再运行 sequence 边界短测。
metadata:
  short-description: EP32 环境预检和边界短测门禁
---

# MegaMoE EP32 环境预检

## 默认行为

服务于 fork 分支 `megamoe_ep32_1230`。默认只扫描并汇报，禁止自动编译、清卡、reset、杀进程、启动 NPU、修改系统或写入凭据。历史文档中的节点、时间和密码不自动延续。

预检结束后必须停住，等待用户明确给出节点列表、可用机时和允许启动的确认。只有“环境检查通过，允许在 `<节点>` 的 `<时间>` 运行边界短测”这类消息才是启动授权。

## 当前代码与测试入口

- 双机 EP32 入口是仓库已有的 `experiments/megamoe/scripts/check_ep32_replay.py`，要求两台机器各 16 个进程。
- `fixed` 用于 CPU Golden 和 NPU 输出、专家计数精度检查，`perf` 用于固定 30 轮性能采集，`replay` 用于图回放检查。
- 通用 `experiments/megamoe/scripts/batch_launch.py` 当前按每机 8 个进程处理 EP32，要求 4 台机器。它不作为本次双机 2×16 入口。
- 临时环境开关是 `DEEPEP_EP32_SEQUENCE_TEST_SEED=1`。宏、seed helper 和 JIT flag 传递代码属于临时测试内容，成功后必须删除。

## 两项修复对应的验收范围

### 序列边界

在新建的 SymmBuffer 上设置 `DEEPEP_EP32_SEQUENCE_TEST_SEED=1`，让设备 counter 直接进入旧 32 位保护线以上。一次进程内连续调用即可覆盖长跑耗尽场景。不要在调用循环中使用 `renew_ep32_epoch`。

### BS 和模型泛化

正确性验收按 BS=1 到 256 全量运行，不只抽取代表点。其中 95、96、97 检查特化路径边界，1、255、256 检查通用范围端点。性能也按 1 到 256 逐项采集，机时不足时要明确区分“全量正确性已完成”和“性能仍是部分采集”。

模型至少分两组：

- Direct96 精确组，`E=416、TopK=6、H=5120、I=2304、S=1`
- 通用组，`E=256、TopK=4、H=4096、I=1664、S=0`

两组分别使用独立 JSON、Golden 和输出目录。模型 JSON 可以放在仓库外，避免把一次性实验配置合入主仓。模型矩阵至少加入不同 H/I、TopK、路由专家数和共享专家数的通用组合，并同时记录 FP8、BF16 输入是否走预期路径。

通用组 JSON 可以按下面内容放到 `/path/to/ep32_generic_4096.json`：

```json
{
  "schema_version": 1,
  "model": {"hidden": 4096, "intermediate_hidden": 1664, "num_experts": 256, "num_topk": 4, "num_shared_experts": 0},
  "decode_bs_values": [1, 32, 64, 95, 96, 97, 128, 192, 255, 256],
  "decode_max_tokens_per_rank": 256,
  "decode_backend": "ep32",
  "prefill_bs_values": [4096],
  "warmup": 20,
  "iters": 30,
  "seed": 20261230,
  "activation_clamp": 10,
  "shared_dtype": "fp8",
  "weight_mode": "list"
}
```

## 预检命令

在每台机器执行，敏感信息只记录路径和摘要。

```bash
hostname
id -un
date -Is
git status --short
git branch --show-current
git rev-parse HEAD
git remote -v
git submodule status --recursive

echo "ASCEND_HOME_PATH=$ASCEND_HOME_PATH"
grep '^Version' "$ASCEND_HOME_PATH/compiler/version.info"
command -v bisheng
command -v cmake

python --version
python -c "import torch, torch_npu; print(torch.__version__, torch_npu.__version__)"
python -c "import deep_ep; print(deep_ep.__file__)"
python -m pip show ascend-deepep

git -C third-party/shmem rev-parse HEAD 2>/dev/null || true
echo "SHMEM_ROOT=${SHMEM_ROOT:-<unset>}"
if [[ -n "${SHMEM_ROOT:-}" && -d "$SHMEM_ROOT" ]]; then git -C "$SHMEM_ROOT" rev-parse HEAD 2>/dev/null || true; fi
test -d "$CATLASS_ROOT" && echo "CATLASS_ROOT=$CATLASS_ROOT"
grep -n 'cann_version\|target\|revision' dependencies.lock.json | head -20

hostname -I
npu-smi info
ps -ef | grep -E 'torchrun|python|deep_ep|megamoe' | grep -v grep || true
```

## 版本和拓扑要求

- 目标硬件是 Ascend950。
- CANN 不低于 9.2.0。首次验证推荐两台都用精确的 9.2.0。9.2.1 虽可能通过版本检查，当前分支没有设备回归，不能和 9.2.0 混用。
- 两台机器的 CANN、bisheng、Python、Torch、torch_npu、SHMEM、wheel 和源码 HEAD 必须一致。
- 按 `dependencies.lock.json` 核对 SHMEM revision。预检不重建依赖，不自行切换版本。
- `NODE_RANK` 是机器编号，不是卡 rank。第一台为 `NODE_RANK=0`，global rank 0–15。第二台为 `NODE_RANK=1`，global rank 16–31。
- `MASTER_ADDR` 是第一台机器的数据网地址。确认两台机器互通，`MASTER_PORT` 和 SHMEM 端口可用，`RUN_DIR` 是相同共享绝对路径或明确记录本地输出收集方式。

## 预检报告

报告至少包含预检时间、节点与 `NODE_RANK`、分支和 HEAD、工作树状态、CANN/bisheng、Torch/torch_npu/Python、SHMEM revision、CATLASS、NPU 数量和占用、网络端点、共享目录、阻塞项和警告项。末尾写明“等待用户确认，未启动 NPU”。

以下任一情况都标记为阻塞并停止：版本不一致、CANN 低于 9.2.0、目标不是 Ascend950、SHMEM 不匹配、存在未知 NPU 任务、网络端口不清楚。

## 用户确认后的运行

用户确认后，两台机器在相同 checkout 中设置。第一台机器使用 `NODE_RANK=0`，global rank 为 0–15。第二台机器使用 `NODE_RANK=1`，global rank 为 16–31。两台都要设置临时开关。

如果 wheel 尚未准备，先在用户确认后的机时内用已核对的 CANN 和 SHMEM 构建一次，记录 wheel 的 SHA-256，并在两台机器安装同一个 wheel。预检阶段不编译，不把未核对的旧 wheel 直接用于短测。

```bash
export NODE_RANK=0  # 第一台。第二台改为 1
export MASTER_ADDR=<第一台机器数据网IP>
export MASTER_PORT=29654
export RUN_DIR=<两台机器都可访问的共享绝对路径>
export CANN_ENV=/path/to/cann/set_env.sh
export CONDA_BASE=/path/to/miniconda
export CONDA_ENV=<已核对的环境名>
export DEEPEP_EP32_SEQUENCE_TEST_SEED=1

export PYTHONPATH="$PWD/experiments/megamoe/python${PYTHONPATH:+:$PYTHONPATH}"
```

如果 SHMEM 数据网和 `MASTER_ADDR` 不同，额外设置 `DEEPEP_SHMEM_ENDPOINT=tcp://<第一台机器SHMEM数据网IP>:26733`。不要在预检阶段启动 `torchrun`。

先准备 CPU Golden。Golden 只生成参考数据，不启动 NPU：

```bash
python experiments/megamoe/scripts/check_ep32_replay.py golden \
  --input fp8 --n256 --bs 96 --golden /path/out/golden_bs96
```

两台机器同时执行同一条 `torchrun` 命令，第一台使用 `NODE_RANK=0`，第二台改为 `NODE_RANK=1`：

```bash
torchrun --nnodes=2 --nproc-per-node=16 \
  --node-rank="$NODE_RANK" \
  --master-addr="$MASTER_ADDR" --master-port="$MASTER_PORT" \
  experiments/megamoe/scripts/check_ep32_replay.py fixed \
  --input fp8 --n256 --bs 96 \
  --golden /path/out/golden_bs96 --out /path/out/fixed_bs96
```

性能采集使用仓库已有的 `perf` 模式。它固定采集 30 轮并输出 `fixed_perf.json`：

```bash
torchrun --nnodes=2 --nproc-per-node=16 \
  --node-rank="$NODE_RANK" \
  --master-addr="$MASTER_ADDR" --master-port="$MASTER_PORT" \
  experiments/megamoe/scripts/check_ep32_replay.py perf \
  --input fp8 --n256 --bs 96 --out /path/out/perf_bs96
```

BS128 需要使用独立的 Golden 和输出目录，将上面命令中的 `96` 替换为 `128`。如果要验证图回放，在同一套 Golden 上使用 `replay`，并给出 `--reference`。

为了验收完整 BS 和通用模型，使用已安装包的 `benchmark` 入口。先为每个 JSON 生成完整 CPU Golden：

```bash
BS_LIST=1,32,64,95,96,97,128,192,255,256
python -m deep_ep_experimental.megamoe.golden \
  --config /path/to/model.json \
  --bs-values "$BS_LIST" \
  --ep-size 32 --ranks 0-31 --input fp8 \
  --golden-dir /path/out/golden-model
```

两台机器同时运行精度矩阵：

```bash
torchrun --nnodes=2 --nproc-per-node=16 \
  --node-rank="$NODE_RANK" \
  --master-addr="$MASTER_ADDR" --master-port="$MASTER_PORT" \
  -m deep_ep_experimental.megamoe.benchmark \
  --config /path/to/model.json --mode accuracy --input fp8 \
  --bs-values "$BS_LIST" \
  --golden-dir /path/out/golden-model \
  --output-dir /path/out/accuracy-model
```

性能矩阵使用完整的 `1,2,...,256` 列表。若机时不足，先采集 `1,96,128,256` 只作为阶段性结果，不能标记为 BS 泛化性能已完成：

```bash
torchrun --nnodes=2 --nproc-per-node=16 \
  --node-rank="$NODE_RANK" \
  --master-addr="$MASTER_ADDR" --master-port="$MASTER_PORT" \
  -m deep_ep_experimental.megamoe.benchmark \
  --config /path/to/model.json --mode perf --input fp8 \
  --bs-values 1,96,128,256 \
  --output-dir /path/out/perf-model
```

## 结果和清理

通过条件是序列边界短测无 trap、timeout 或 sequence mismatch，Direct96 和通用模型的 BS=1..256 精度全部通过，性能入口对已声明范围生成完整的 `profiling.json` 或 `fixed_perf.json`。每个 case 还要核对 `resources.json` 中的 backend、`native_enabled`、`ep32_variant`、capacity 和实际 BS，确认 BS96 只在精确模型几何下进入 Direct96，其他 BS 和模型按通用路径运行。检查：

```bash
find /path/out -name 'fixed_metrics.json' -o -name 'fixed_perf.json' -o -name 'plan.json' -o -name 'result.json'
grep -RniE 'trap|timeout|mismatch|Traceback|error' /path/out || true
```

该短测同时覆盖 sequence 边界、精度和性能入口。它不能替代长期资源泄漏、CQ 堵塞或完整 BS 矩阵验证。成功后把输出保留在仓库外，删除临时宏、`Legacy32BoundarySequenceSeed` 和 JIT flag 传递代码，再用 `git grep` 和 `git diff --check` 确认无残留。清理提交是否 push 仍需用户明确指令。
