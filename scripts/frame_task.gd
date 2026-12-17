class_name FrameTask
extends RefCounted

## Runs `work` on a worker thread and waits for it a frame at a time, so a
## long stretch of pure CPU work (encoding a full-size picture) never
## freezes the app. The task is joined once: when it finishes, when this
## owner is freed (an await dropped mid-wait), or when the tree quits
## while it still runs, so it never outlives the engine.

static var _running: Array[int] = []
static var _exit_hooked := false
## Main thread id (captured on the main thread in _hook_exit / Main._ready):
## the pumped joins serve render flushes only there; pool threads must
## wait collaboratively or a task queued behind them never runs.
static var _main_tid := 0
var _task := -1

## Awaitable: returns once `work` has run. Pass results out through a
## captured Array or Dictionary.
static func run(work: Callable, label: String, tree: SceneTree) -> void:
	await FrameTask.new()._run(work, label, tree)

func _run(work: Callable, label: String, tree: SceneTree) -> void:
	_hook_exit(tree)
	_task = WorkerThreadPool.add_task(work, false, label)
	_running.append(_task)
	while not WorkerThreadPool.is_task_completed(_task):
		await tree.process_frame
	_join(_task)
	_task = -1

## Joins a task. On the main thread it serves render flushes while
## waiting: the task may queue behind pool work whose texture saves need
## main-thread flushes, which a plain blocking join would starve into a
## deadlock. On a pool thread it waits collaboratively instead (a pumped
## wait there deadlocks on a one-thread pool: the waited task queues
## behind the waiter). Instant for an already-completed task.
static func join_pumped(task: int) -> void:
	if OS.get_thread_caller_id() == _main_tid:
		while not WorkerThreadPool.is_task_completed(task):
			RenderingServer.force_sync()
			OS.delay_msec(1)
	WorkerThreadPool.wait_for_task_completion(task)

## Group twin of join_pumped.
static func join_group_pumped(group: int) -> void:
	if OS.get_thread_caller_id() == _main_tid:
		while not WorkerThreadPool.is_group_task_completed(group):
			RenderingServer.force_sync()
			OS.delay_msec(1)
	WorkerThreadPool.wait_for_group_task_completion(group)

## Static, so the predelete join calls no method on the instance being freed.
static func _join(task: int) -> void:
	if task != -1 and task in _running:
		_running.erase(task)
		join_pumped(task)

func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		FrameTask._join(_task)

static func _hook_exit(tree: SceneTree) -> void:
	_main_tid = OS.get_thread_caller_id()
	if _exit_hooked or tree == null or tree.root == null:
		return
	_exit_hooked = true
	tree.root.tree_exiting.connect(func() -> void:
		for t in _running.duplicate():
			_join(t))
