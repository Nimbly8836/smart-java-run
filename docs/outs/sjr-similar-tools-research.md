# smart-java-run（sjr）类似工具研究报告

- **研究主题**：Spring Boot 项目识别、构建、运行与热更新工具对比
- **研究范围**：Maven/Gradle 自动识别、可执行 Spring Boot JAR、daemon 生命周期、watch 编译、JRebel/Hotswap、多项目、配置和 MCP/AI 集成
- **资料原则**：仅使用项目官方文档、官方仓库 README/源码或官方产品页；“未见支持”表示在本报告列出的官方资料中未发现相应的应用级能力，不等同于工具绝对不可能通过扩展实现。
- **调查日期**：2026-09-03

## 1. 结论摘要

没有一个被调查的工具完整覆盖 sjr 的能力组合。现有工具主要分成几类：

1. **Spring Boot Maven/Gradle 插件**负责构建、打包和开发时运行，但把项目识别、应用进程管理和日志管理留给构建工具或 IDE。
2. **Spring Boot DevTools**负责 classpath 变化后的快速 restart、资源刷新和 LiveReload，不负责构建、JAR 选择或 daemon 管理。
3. **JRebel/HotswapAgent**负责运行中的类/资源重定义，定位是 JVM agent，而不是项目运行器。
4. **mvnd/Gradle Continuous Build**改善构建进程或持续编译，daemon 语义属于构建层，不是 Spring Boot 应用层。
5. **JBang**强调无配置运行 Java 源文件和 JAR，适合脚本/轻量入口，不是 Maven/Gradle Spring Boot 项目的应用生命周期控制器。

因此，sjr 的差异化定位是合理的：**以项目目录为边界，把 Maven/Gradle 检测、Spring Boot 可执行 JAR 构建、受控应用 daemon、watch 编译、JRebel agent 和 MCP 结构化控制统一起来**。建议继续保持“薄封装、复用 Maven/Gradle/JVM 热更新机制”的方向，而不是重新实现构建器或类重定义器。

## 2. 被调查工具与官方资料

| 工具/项目 | 官方资料 | 主要定位 |
| --- | --- | --- |
| Spring Boot Maven Plugin | [Using the Plugin](https://docs.spring.io/spring-boot/maven-plugin/using.html)、[Goals](https://docs.spring.io/spring-boot/maven-plugin/goals.html)、[Run](https://docs.spring.io/spring-boot/maven-plugin/run.html)、[Integration Tests](https://docs.spring.io/spring-boot/maven-plugin/integration-tests.html) | Maven 下的 Spring Boot 打包、运行和集成测试生命周期 |
| Spring Boot Gradle Plugin | [官方 Gradle Plugin 文档](https://docs.spring.io/spring-boot/gradle-plugin/index.html)、[Running your Application with Gradle](https://docs.spring.io/spring-boot/gradle-plugin/running.html) | Gradle 下的 `bootJar`、`bootRun` 等任务 |
| Spring Boot DevTools | [Developer Tools](https://docs.spring.io/spring-boot/reference/using/devtools.html) | 开发时 restart、资源刷新和 LiveReload |
| JRebel | [官方产品页](https://www.jrebel.com/software/jrebel/)、[IntelliJ Quick Start](https://www.jrebel.com/products/jrebel/quickstart/intellij) | 商业 JVM 热重载，尽量保留运行时状态 |
| HotswapAgent | [官方 GitHub 仓库 README](https://github.com/HotswapProjects/HotswapAgent)、[项目站点](http://hotswapagent.org/) | JVM 类/资源重定义及框架插件体系 |
| Maven Daemon（mvnd） | [Apache Maven mvnd 官方仓库](https://github.com/apache/maven-mvnd) | 复用长期存活 Maven daemon，加速重复构建 |
| Gradle Continuous Build | [Gradle 官方文档](https://docs.gradle.org/current/userguide/continuous_builds.html) | 输入文件变化后持续执行 Gradle 任务 |
| Maven 多模块 | [Apache Maven Guide to Multiple Modules](https://maven.apache.org/guides/mini/guide-multiple-modules.html) | reactor 收集、排序和构建模块 |
| Gradle 多项目 | [Gradle Multi-Project Builds](https://docs.gradle.org/current/userguide/multi_project_builds.html) | root project、subprojects、并行执行与复用 |
| JBang | [官方 GitHub 仓库 README](https://github.com/jbangdev/jbang)、[官方文档](https://jbang.dev/documentation/jbang/latest/) | 直接运行 Java 源文件、JAR、依赖和 JDK |
| MCP | [MCP 官方生命周期规范](https://modelcontextprotocol.io/specification/2025-06-18/basic/lifecycle) | AI 客户端与工具服务器的初始化、能力协商和运行通信 |

本仓库自身的对照资料为：[`README.md`](../../README.md)、[`lib/sjr/project.rb`](../../lib/sjr/project.rb)、[`lib/sjr/detectors.rb`](../../lib/sjr/detectors.rb)、[`lib/sjr/process_manager.rb`](../../lib/sjr/process_manager.rb)、[`lib/sjr/watcher.rb`](../../lib/sjr/watcher.rb)、[`lib/sjr/jrebel.rb`](../../lib/sjr/jrebel.rb)、[`lib/sjr/mcp/server.rb`](../../lib/sjr/mcp/server.rb) 及 `lib/sjr/services/` 下的服务实现。

## 3. 能力对比

符号含义：**原生** = 官方直接提供；**间接** = 依赖另一层工具或额外配置；**未见** = 在所列官方资料中未发现该能力。

| 能力 | sjr | Maven Plugin | Gradle Plugin / Continuous Build | DevTools | JRebel | HotswapAgent | mvnd | JBang |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 按项目自动识别 Maven/Gradle | **原生**：向上查找 `sjr.toml`、`pom.xml`/`mvnw`、Gradle 构建文件 | **间接**：由 Maven 调用，插件本身不承担跨工具项目发现 | **间接**：由 Gradle wrapper/Gradle 调用 | 未见 | 未见 | 未见 | Maven 项目内使用 | 未见为 Maven/Gradle 项目发现 |
| 构建 Spring Boot 可执行 JAR | **原生**：自动选择 Maven `package` 或 Gradle `bootJar`，再检测 runnable JAR | **原生**：`repackage` 把 JAR/WAR 变为可执行归档 | **原生**：插件提供可执行 JAR/WAR 打包；任务由 Gradle 执行 | 未见 | 未见 | 未见 | **间接**：加速 Maven 构建，可运行插件目标 | 运行已有 JAR；不以 Spring Boot 构建为核心 |
| 运行 Spring Boot | **原生**：`java -jar`，可传 profile、JVM 参数和应用参数 | **原生**：`mvn spring-boot:run`，forked process；也有 `start` | **原生**：`./gradlew bootRun`，基于 `JavaExec` 和 runtime classpath | **间接**：附着于应用开发运行方式 | 附着到正在运行的 JVM | 附着到正在运行的 JVM | 构建层能力 | **原生**：运行 JAR/Java 源文件，但非 Spring Boot 专用 |
| daemon start/stop/status/logs/restart | **原生且统一**：`start/stop/status/logs/restart`，PID、日志和受控进程身份 | **部分**：`start` 非阻塞、`stop` 供集成测试生命周期使用；官方资料未提供 sjr 式 status/logs/restart 控制器 | Gradle daemon 是构建 daemon；不是应用 daemon，官方 Continuous Build 以交互进程/取消机制结束 | 未见 | 未见 | 未见 | **构建 daemon**，不是应用 daemon | 未见应用 daemon 管理 |
| watch 编译 | **原生**：轮询、debounce，自动推断 Maven `compile`/Gradle `classes` | **间接**：重新编译后可触发 DevTools；插件资料未提供通用持续 watch | **原生（构建层）**：`--continuous` 监听任务输入并重新执行 | **间接**：classpath 重新编译后自动 restart | 通常与 IDE/build 编译配合；重载本身不负责编译 | 与 IDE HotSwap/编译配合；agent 不负责项目 watch | 未见应用 watch | 未见本报告范围内的 Maven/Gradle watch |
| JRebel/Hotswap | **原生接入**：解析 agent JAR/native agent，并组合 watch 编译 | 未见内置 agent 管理 | 未见内置 agent 管理 | 官方明确：使用 JRebel 时自动 restart 会关闭，改由动态类重载 | **核心能力**：变更即时可见、尽量保留应用状态 | **核心能力**：运行时类/资源重定义和框架插件 | 未见 | 未见 |
| 配置文件 | **原生**：`sjr.toml`，含 app/run/env/jrebel/watch/paths；还加载 `.env` | `pom.xml`、Maven 参数和 Spring 配置 | `build.gradle(.kts)`、Gradle 参数和 Spring 配置 | `application.properties/yaml` 与系统属性 | IDE/产品配置和 agent 配置 | `hotswap-agent.properties`、JVM 参数及插件配置 | Maven 配置和 `~/.m2` 相关配置 | 脚本注释依赖、catalog 等 JBang 配置 |
| 多项目管理 | **有限**：能向上发现项目，能从嵌套模块寻找 JAR；单次运行以一个项目/root 为边界 | **强**：reactor 收集模块、按依赖排序、支持 `--also-make` 等 | **强**：root project + subprojects，支持模块化和并行执行 | 官方提示多模块可能发生 classloader 问题，需调整 restart classloader | 依赖 IDE/构建输出和应用部署结构 | 插件按框架增强，不负责模块编排 | Maven 多模块构建加速 | 非 Maven/Gradle reactor 模型 |
| MCP/AI 控制面 | **原生**：stdio MCP，提供 init/start/stop/restart/status/logs 结构化工具 | 未见 Spring Boot Maven Plugin 原生 MCP | 未见 Gradle/Spring Boot Plugin 原生 MCP | 未见 | 未见 | 未见 | 未见 | 未见 |

## 4. 逐项差异分析

### 4.1 项目识别与构建

sjr 把“我当前所在目录对应哪个 Spring Boot 项目”作为入口问题：向上查找配置或 Maven/Gradle 标志文件；自动构建时使用 Maven wrapper/Maven 或 Gradle wrapper/Gradle。它还对 Maven repackaged JAR、`.jar.original`、plain/source/javadoc JAR 做选择和排除。

Maven/Gradle 官方插件则假设调用者已经在正确的构建项目中。Maven 插件的 `repackage`、`run`、`start`/`stop` 是 Maven goal；Gradle 插件的 `bootRun` 是 Gradle task。它们对各自构建模型更深入、更准确，但没有 sjr 的跨构建工具统一入口。

**差异结论**：sjr 的价值不是替代 `mvn package`、`bootJar` 或 `bootRun`，而是提供一个跨 Maven/Gradle 的项目级 facade；构建细节仍应交给官方插件。

### 4.2 应用 daemon 生命周期

Spring Boot Maven Plugin 的 `start`/`stop` 是为集成测试设计的：官方文档说明应用在独立进程启动，并通过 JMX 通信，通常在测试前后配对使用。这与 sjr 的长期开发 daemon 不同。sjr 保存 `.sjr/app.pid` 和 `.sjr/app.log`，通过预期 JAR 路径校验进程身份，并为 `status`、日志 tail/level/follow、强制停止和 restart 提供统一服务。

mvnd 的 daemon 也不能直接视为竞争的应用 daemon：它长期驻留的是 Maven 构建 JVM，用于缓存 classloader/JIT 和处理后续构建请求。Gradle daemon 与 Continuous Build 同理，解决的是构建执行效率和持续执行，不是“启动一个 Spring Boot JAR、查看其状态和日志”。

**差异结论**：sjr 应继续明确区分“构建 daemon”和“应用 daemon”，避免把 Maven/Gradle daemon 的生命周期误报为应用已运行。

### 4.3 Watch、Restart 与 Reload

Gradle Continuous Build 会在任务输入变化后重新执行请求的任务，并有 quiet period；官方也说明它依赖文件系统 watching、不能与 `--no-daemon` 一起使用，并有目录创建、项目外文件和构建逻辑变化等限制。sjr 当前 watcher 是应用级辅助进程，使用配置路径、轮询和 debounce，编译失败记录到 watch 日志但不直接杀掉应用；这给 Maven 和 Gradle 提供了相对一致的行为，但不如 Gradle 对任务输入/增量构建的理解深入。

Spring Boot DevTools 的关键边界是：它监视 classpath，文件必须先被 IDE 或构建插件重新编译；目录 classpath 变化通常触发 restart。官方还说明，完整打包应用以 `java -jar` 启动时 DevTools 默认被禁用，并且使用 JRebel 时自动 restart 会让位于动态类重载。DevTools 的 restart 使用两个 classloader，在多模块项目中可能出现 classloading 问题。

JRebel 和 HotswapAgent 的职责更靠近 JVM：JRebel 以避免 redeploy、保留应用状态为卖点；HotswapAgent README 将能力定义为运行时类和资源重定义，并通过 Spring、Hibernate、Logback 等插件适配框架。二者都不取代 Maven/Gradle 编译，也不提供 sjr 的应用 PID/log/status 管理。

**差异结论**：sjr 的 watch 是“检测并编译”，JRebel/HotswapAgent 是“加载已编译产物”，DevTools 是“检测 classpath 后 restart/刷新”。三者不是同一层；sjr 文档中把这条链路拆开说明是正确的。

### 4.4 配置与多项目

sjr 的 `sjr.toml` 把 app、run、env、jrebel、watch、paths 集中在运行器配置中，并支持 `.env`。Maven 和 Gradle 的官方配置能力更广，分别以 POM 或 Gradle DSL 为中心；Spring profile、JVM 参数和应用参数也可以通过各自插件配置。

Maven reactor 会收集模块、按依赖和声明顺序排序，并提供 `--resume-from`、`--also-make`、`--also-make-dependents` 等选项。Gradle 多项目模型明确区分 root project 与 subprojects，并支持并行执行和模块复用。相比之下，sjr 的嵌套 JAR 搜索解决的是“找到要运行的产物”，不是“构建并管理所有模块的 reactor”。

**差异结论**：当前 sjr 适合单个可运行 Spring Boot 应用或已由 Maven/Gradle 构建定义好的多模块仓库；若要增强多项目，应优先增加显式 module selector、模块级 JAR/构建配置和冲突诊断，而不是复制 Maven reactor/Gradle project graph。

### 4.5 MCP/AI 集成

sjr 已有 stdio MCP server，将 init、start、stop、restart、status、logs 暴露为结构化工具；smart init 还能推断 Maven/Gradle 项目和 watch 路径。MCP 官方生命周期要求客户端先 `initialize`，完成协议版本和能力协商，再进入正常操作阶段；sjr 的 MCP 设计与这种工具服务器模型相符。

在本报告调查的 Maven、Gradle、Spring Boot、DevTools、JRebel、HotswapAgent、mvnd 和 JBang 官方资料中，未发现一个提供与 sjr 相同的“应用运行器 MCP 控制面”。这些工具可以被 AI 通过 shell、IDE、Gradle Tooling API 或项目自身集成间接调用，但那不等于其原生 MCP server。

**差异结论**：MCP 是 sjr 最清晰的独特能力之一。应继续保持返回结构化状态、错误码、PID、日志路径和 watch 状态，避免让 AI 解析 CLI 文本；同时严格保留 stop/restart 等破坏性操作的确认语义。

## 5. 推荐结论

### 对使用者的推荐

- **只想在标准 Maven/Gradle 项目中开发运行**：优先使用官方 `spring-boot:run` 或 `bootRun`，并根据需要添加 DevTools。
- **需要编译任务持续执行**：Gradle 项目可评估官方 `--continuous`；Maven 项目仍以外部 watch 或 sjr 的统一 watcher 更方便。
- **需要尽量保留应用状态、减少 restart**：评估 JRebel；希望使用开源 agent/插件体系时评估 HotswapAgent，并确认 JDK/DCEVM、框架插件和许可证要求。
- **需要跨 Maven/Gradle、可脚本化的应用管理**：使用 sjr；它在项目发现、可执行 JAR 运行、daemon stop/status/logs/restart 和 MCP 方面覆盖最完整。
- **需要加速 Maven 重复构建但不需要应用管理**：评估 mvnd；它不能替代 sjr 的应用 daemon。
- **需要直接运行 Java 源文件或普通 JAR**：评估 JBang；它不是本报告意义上的 Spring Boot 项目运行器替代品。

### 对 sjr 后续演进的推荐

1. **保持薄层架构**：继续调用 Maven/Gradle 官方命令和产物规则，不复制构建器、增量编译器或 class redefinition 实现。
2. **加强多项目显式性**：增加可选模块名/模块根目录配置；当多个 runnable JAR 候选存在时，返回候选列表和选择理由，而不是静默猜测。
3. **区分三种热更新模式**：在 status/logs 中明确显示“watch 编译”“DevTools restart”“JRebel/Hotswap reload”是不同机制；不要把编译成功等同于应用已 reload。
4. **保留并增强 daemon 安全性**：继续使用 PID、命令行身份校验、单实例约束、过期 PID 清理和 stop/restart 确认；这正是构建插件和 agent 不提供的边界能力。
5. **完善 watch 后端适配**：Maven 继续使用 `compile -DskipTests`；Gradle 可允许选择 sjr watcher 或委托 `--continuous`，但要清晰记录取消、日志和 daemon 归属。
6. **深化 MCP 结构化接口**：补充项目发现/候选 JAR/构建计划的只读工具；保留 `dryRun` 和 `confirm`，并让错误码区分无项目、无 runnable JAR、watch 路径危险、构建失败和进程身份不匹配。
7. **把配置边界写清楚**：sjr.toml 只管理运行器行为；依赖、模块拓扑、编译和打包规则仍以 `pom.xml`/`build.gradle(.kts)` 为权威，避免出现两套互相冲突的构建配置。

## 6. 主要事实的来源索引

- Maven 插件提供 `run` goal，并以 forked process 运行：<https://docs.spring.io/spring-boot/maven-plugin/run.html>
- Maven 插件提供 `repackage`、`run`、`start`、`stop` 等 goals：<https://docs.spring.io/spring-boot/maven-plugin/goals.html>
- Maven `start`/`stop` 通过独立进程和 JMX 服务于集成测试：<https://docs.spring.io/spring-boot/maven-plugin/integration-tests.html>
- Gradle `bootRun` 是 `JavaExec` 子类并使用 main source set runtime classpath：<https://docs.spring.io/spring-boot/gradle-plugin/running.html>
- DevTools 的依赖方式、打包禁用、restart classloader、classpath 触发和 JRebel 互斥行为：<https://docs.spring.io/spring-boot/reference/using/devtools.html>
- Gradle Continuous Build 的 `--continuous`、quiet period、文件 watching 和限制：<https://docs.gradle.org/current/userguide/continuous_builds.html>
- Maven reactor 的模块收集、排序及多模块选项：<https://maven.apache.org/guides/mini/guide-multiple-modules.html>
- Gradle root project/subprojects 多项目布局：<https://docs.gradle.org/current/userguide/multi_project_builds.html>
- JRebel 的即时变更、避免 redeploy 和状态保持定位：<https://www.jrebel.com/software/jrebel/>
- HotswapAgent 的运行时类/资源重定义、JVM/DCEVM 启动方式和框架插件：<https://github.com/HotswapProjects/HotswapAgent>
- mvnd 的长期存活构建 daemon、缓存 classloader/JIT 和多请求服务：<https://github.com/apache/maven-mvnd>
- JBang 的直接运行 Java 源文件/JAR、依赖解析、编译缓存和 JDK 管理：<https://github.com/jbangdev/jbang>；<https://jbang.dev/documentation/jbang/latest/>
- MCP 初始化阶段、能力协商和生命周期：<https://modelcontextprotocol.io/specification/2025-06-18/basic/lifecycle>
