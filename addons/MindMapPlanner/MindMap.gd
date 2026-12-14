@tool
extends EditorDock

enum Mode { SELECT, RECONNECT, STYLE }
enum NewFlags { CONNECT_TO_LAST = 1, COPY_LAST_STYLE = 2 }

@export var tool_group: ButtonGroup
@onready var new_options: MenuButton = %NewOptions

@onready var graph_select: OptionButton = %GraphSelect
@onready var graph_dialog: AcceptDialog = %GraphDialog

@onready var canvas: ColorRect = %Canvas
@onready var node_transform: Node2D = %NodeTransform
@onready var connection_transform: Node2D = %ConnectionTransform

@onready var setting_container: PanelContainer = %SettingContainer
@onready var node_settings: VBoxContainer = %NodeSettings
@onready var connection_settings: VBoxContainer = %ConnectionSettings

static var singleton: MindMap.MindDock

var save_shortcut: Shortcut

var current_mode: int = Mode.SELECT
var new_flags: int = 0

var map_path: String
var graphs: Array[MindGraph]
var active_graph: MindGraph

var panning_from := Vector2.INF
var panning_origin: Vector2

var undo_redo: UndoRedo
var last_saved_version := 1

var selected_node: MindMap.MindNode:
	set(sn):
		if selected_node == sn:
			return
		
		if selected_node:
			selected_node.unselect()
		selected_node = sn
		if selected_node:
			last_selected = selected_node
			selected_node.draw_selection = true
			selected_node.queue_redraw()

var selected_connection: MindMap.MindConnection:
	set(sc):
		if selected_connection == sc:
			return
		
		if selected_connection:
			selected_connection.draw_selection = false
			selected_connection.queue_redraw()
		selected_connection = sc
		if selected_connection:
			selected_connection.draw_selection = true
			selected_connection.queue_redraw()

var last_selected: MindMap.MindNode

func _enter_tree() -> void:
	if not is_part_of_edited_scene() and not undo_redo:
		undo_redo = UndoRedo.new()
		undo_redo.version_changed.connect(update_tile)
		singleton = self

func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		if singleton == self:
			undo_redo.free()
			singleton = null

func update_tile():
	if last_saved_version == undo_redo.get_version():
		title = "MindMap"
	else:
		title = "MindMap(*)"

func update_graph_list() -> bool:
	graph_select.clear()
	
	var found_current: bool
	for graph in graphs:
		graph_select.add_item(graph.name)
		if graph == active_graph:
			found_current = true
			graph_select.select(graph_select.item_count - 1)
	
	return found_current

func set_active_graph(graph: MindGraph):
	for node in node_transform.get_children():
		node_transform.remove_child(node)
	for node in connection_transform.get_children():
		connection_transform.remove_child(node)
	
	selected_node = null
	selected_connection = null
	set_active_settings(null)
	
	for node in graph.nodes:
		node_transform.add_child(node)
	for node in graph.connections:
		connection_transform.add_child(node)
	
	active_graph = graph
	canvas.color = active_graph.background_color

func create_node() -> MindMap.MindNode:
	var node: MindMap.MindNode = preload("uid://c3hsdtwaq6jig").instantiate()
	node.reset_size()
	node.check_edit = _can_edit
	node.selected.connect(_on_node_selected.bind(node))
	node.connected.connect(_attempt_connection.bind(node))
	return node

func create_connection(node1: MindMap.MindNode, node2: MindMap.MindNode) -> MindMap.MindConnection:
	var connection: MindMap.MindConnection = preload("uid://b64kn0iru4hto").instantiate()
	connection.node1 = node1
	connection.node2 = node2
	connection.selected.connect(_on_connection_selected.bind(connection))
	return connection

func add_connection(connection: MindMap.MindConnection):
	var graph := active_graph
	
	undo_redo.create_action("Add Connection")
	undo_redo.add_do_method(func():
		graph.connections.append(connection)
		if graph == active_graph:
			connection_transform.add_child(connection))
	undo_redo.add_undo_method(func():
		graph.connections.erase(connection)
		if graph == active_graph:
			connection_transform.remove_child(connection))
	undo_redo.add_do_reference(connection)
	undo_redo.commit_action()

func remove_connection(connection: MindMap.MindConnection):
	var graph := active_graph
	var index := graph.connections.find(connection)
	
	undo_redo.create_action("Remove Connection")
	undo_redo.add_do_method(func():
		graph.connections.erase(connection)
		if graph == active_graph:
			connection_transform.remove_child(connection))
	undo_redo.add_undo_method(func():
		graph.connections.insert(index, connection)
		if graph == active_graph:
			connection_transform.add_child(connection))
	undo_redo.add_undo_reference(connection)
	undo_redo.commit_action()

func set_active_settings(settings: Control):
	node_settings.visible = settings == node_settings
	connection_settings.visible = settings == connection_settings
	setting_container.visible = settings != null

func save_map():
	var data: Array[Dictionary]
	
	for graph in graphs:
		var graph_data: Dictionary[String, Variant]
		graph_data["name"] = graph.name
		graph_data["background_color"] = graph.background_color
		graph_data["selection_color"] = graph.selection_color
		
		var nodes: Array[Dictionary]
		for node in graph.nodes:
			nodes.append(node.get_data())
		graph_data["nodes"] = nodes
		
		var connections: Array[Dictionary]
		for connection in graph.connections:
			connections.append(connection.get_data())
		graph_data["connections"] = connections
		
		data.append(graph_data)
	
	var file := FileAccess.open(map_path, FileAccess.WRITE)
	file.store_string(JSON.stringify(data, "	", false))
	
	last_saved_version = undo_redo.get_version()
	update_tile()

func undo() -> bool:
	if undo_redo.has_undo():
		var action_name := undo_redo.get_current_action_name()
		undo_redo.undo()
		print(tr("MindMap undo: %s") % action_name)
		return true
	return false

func redo() -> bool:
	if undo_redo.redo():
		print(tr("MindMap redo: %s") % undo_redo.get_current_action_name())
		return true
	return false

func _ready() -> void:
	if is_part_of_edited_scene():
		return
	
	save_shortcut = EditorInterface.get_editor_settings().get_shortcut("script_editor/save")
	graph_dialog.hide()
	set_active_settings(null)
	
	tool_group.pressed.connect(_on_tool_changed)
	
	if not FileAccess.file_exists(map_path):
		var default_graph := MindGraph.new()
		default_graph.name = "New Graph"
		graphs.append(default_graph)
	else:
		var data: Array = JSON.parse_string(FileAccess.get_file_as_string(map_path))
		
		for graph: Dictionary in data:
			var mind_graph := MindGraph.new()
			mind_graph.name = graph["name"]
			
			for node_data: Dictionary in graph["nodes"]:
				var node := create_node()
				node.graph = mind_graph
				node.set_data(node_data)
				mind_graph.nodes.append(node)
			
			for connection_data: Dictionary in graph["connections"]:
				var node1 := mind_graph.nodes[connection_data["node1"]]
				var node2 := mind_graph.nodes[connection_data["node2"]]
				var connection := create_connection(node1, node2)
				connection.graph = mind_graph
				connection.set_data(connection_data)
				mind_graph.connections.append(connection)
			
			graphs.append(mind_graph)
	
	graph_dialog.load_graphs(graphs)
	
	var popup := new_options.get_popup()
	popup.hide_on_checkable_item_selection = false
	popup.set_item_tooltip(popup.get_item_index(NewFlags.CONNECT_TO_LAST), "If enabled, the new node will be connected to the last selected node.")
	popup.set_item_tooltip(popup.get_item_index(NewFlags.COPY_LAST_STYLE), "If enabled, the new node will copy the style of last selected node.")
	popup.index_pressed.connect(_on_new_flag_toggled)
	
	set_active_graph(graphs[0])
	update_graph_list()

func _on_tool_changed(tool: Button) -> void:
	current_mode = tool.get_index()
	
	if current_mode == Mode.SELECT:
		if selected_node:
			set_active_settings(node_settings)
		elif selected_connection:
			set_active_settings(connection_settings)
	else:
		set_active_settings(null)

func _on_add_node() -> void:
	var node := create_node()
	node.position = -node_transform.position + size * 0.5 - node.size * 0.5
	node.graph = active_graph
	if new_flags & NewFlags.COPY_LAST_STYLE and last_selected:
		node.copy_style(last_selected)
	
	var graph := active_graph
	
	undo_redo.create_action("Add Node")
	undo_redo.add_do_method(func():
		graph.nodes.append(node)
		if graph == active_graph:
			node_transform.add_child(node))
	undo_redo.add_undo_method(func():
		graph.nodes.erase(node)
		if graph == active_graph:
			node_transform.remove_child(node))
	undo_redo.add_do_reference(node)
	
	if new_flags & NewFlags.CONNECT_TO_LAST and last_selected:
		var connection := create_connection(last_selected, node)
		connection.graph = active_graph
		add_connection(connection)
	
	undo_redo.commit_action()
	
	tool_group.get_buttons()[Mode.SELECT].press()
	_on_node_selected(node)

func _manage_graphs() -> void:
	graph_dialog.popup_centered()

func _on_graph_dialog_visibility_changed() -> void:
	if not graph_dialog or graph_dialog.visible:
		return
	if not graphs.is_empty() and not update_graph_list():
		set_active_graph(graphs[0])

func _on_graph_selected(index: int) -> void:
	set_active_graph(graphs[index])

func _on_node_selected(node: MindMap.MindNode):
	if selected_node == node:
		return
	
	if selected_node:
		match current_mode:
			Mode.RECONNECT:
				_attempt_connection(node)
				return
			
			Mode.STYLE:
				var old_data := node.get_data()
				node.copy_style(selected_node)
				var new_data := node.get_data()
				
				if new_data == old_data:
					return
				
				undo_redo.create_action("Copy Style")
				undo_redo.add_do_method(node.set_style_data.bind(new_data))
				undo_redo.add_undo_method(node.set_style_data.bind(old_data))
				undo_redo.commit_action(false)
				
				return
	
	selected_node = node
	selected_connection = null
	node_settings.set_node(node)
	
	if current_mode == Mode.SELECT:
		set_active_settings(node_settings)
	else:
		set_active_settings(null)

func _on_connection_selected(connection: MindMap.MindConnection):
	if selected_connection == connection:
		return
	
	selected_node = null
	selected_connection = connection
	connection_settings.set_connection(connection)
	set_active_settings(connection_settings)

func _attempt_connection(to_node: Control):
	if not selected_node or selected_node == to_node:
		return
	
	for connection in connection_transform.get_children():
		if (connection.node1 == selected_node and connection.node2 == to_node) or (connection.node1 == to_node and connection.node2 == selected_node):
			prints(connection.node1, connection.node2)
			remove_connection(connection)
			return
	
	var connection := create_connection(selected_node, to_node)
	connection.graph = active_graph
	add_connection(connection)

func _on_new_flag_toggled(idx: int):
	var popup := new_options.get_popup()
	var pressed := not popup.is_item_checked(idx)
	popup.set_item_checked(idx, pressed)
	
	var flag := popup.get_item_id(idx)
	if pressed:
		new_flags |= flag
	else:
		new_flags ^= flag

func _on_graph_dialog_graph_changed(graph: MindGraph) -> void:
	if graph == active_graph:
		canvas.color = graph.background_color
		if selected_node:
			selected_node.queue_redraw()
		
		if selected_connection:
			selected_connection.queue_redraw()

func _can_edit() -> bool:
	return current_mode == Mode.SELECT

func _on_canvas_mouse_entered() -> void:
	var current_focus := get_viewport().gui_get_focus_owner()
	if current_focus is LineEdit and current_focus.is_editing():
		return
	
	canvas.grab_focus()

func _on_canvas_gui_input(event: InputEvent) -> void:
	var k := event as InputEventKey
	if k and k.pressed:
		if not k.echo and save_shortcut.matches_event(event):
			if last_saved_version != undo_redo.get_version():
				save_map()
				accept_event()
		elif event.is_action(&"ui_graph_delete", true):
			if selected_node:
				undo_redo.create_action("Delete Node")
				
				var graph := active_graph
				var node := selected_node
				var index := graph.nodes.find(node)
				
				undo_redo.add_do_method(func():
					graph.nodes.erase(node)
					node_transform.remove_child(node))
				undo_redo.add_undo_method(func():
					graph.nodes.insert(index, node)
					node_transform.add_child(node)
					node_transform.move_child(node, index))
				undo_redo.add_undo_reference(node)
				
				for connection in graph.connections:
					if connection.node1 == node or connection.node2 == node:
						remove_connection(connection)
				
				undo_redo.commit_action()
				
				selected_node = null
				set_active_settings(null)
				accept_event()
			elif selected_connection:
				remove_connection(selected_connection)
				accept_event()
		elif event.is_action(&"ui_undo", true):
			if not undo():
				print("MindMap: Noting to undo.")
			accept_event()
		elif event.is_action(&"ui_redo", true):
			if not redo():
				print("MindMap: Noting to redo.")
			accept_event()
		
		return
	
	var mb := event as InputEventMouseButton
	if mb:
		if mb.button_index == MOUSE_BUTTON_MIDDLE:
			if mb.pressed:
				panning_from = mb.position
				panning_origin = node_transform.position
			else:
				panning_from = Vector2.INF
		
		elif mb.button_index == MOUSE_BUTTON_LEFT:
			selected_node = null
			selected_connection = null
			set_active_settings(null)
		
		return
	
	if not panning_from.is_finite():
		return
	
	var mm := event as InputEventMouseMotion
	if mm:
		var warped: bool
		if mm.position.x >= canvas.size.x:
			canvas.warp_mouse(Vector2(mm.position.x - canvas.size.x, mm.position.y))
			panning_from.x -= canvas.size.x
			warped = true
		elif mm.position.x < 0:
			canvas.warp_mouse(Vector2(canvas.size.x + mm.position.x, mm.position.y))
			panning_from.x += canvas.size.x
			warped = true
		
		if mm.position.y >= canvas.size.y:
			canvas.warp_mouse(Vector2(mm.position.x, mm.position.y - canvas.size.y))
			panning_from.y -= canvas.size.y
			warped = true
		elif mm.position.y < 0:
			canvas.warp_mouse(Vector2(mm.position.x, canvas.size.y + mm.position.y))
			panning_from.y += canvas.size.y
			warped = true
		
		if not warped:
			node_transform.position = panning_origin + (mm.position - panning_from)
			connection_transform.position = node_transform.position

func _recenter_view() -> void:
	var center := Vector2()
	if not active_graph.nodes.is_empty():
		var center_node := active_graph.nodes[0]
		center = center_node.position + center_node.size * 0.5
	
	center -= canvas.size * 0.5
	node_transform.position = -center
	connection_transform.position = -center

class MindGraph:
	var name: String
	var nodes: Array[MindMap.MindNode]
	var connections: Array[MindMap.MindConnection]
	
	var default_node: MindMap.MindNode
	var default_connection: MindMap.MindConnection
	
	var background_color := Color("404040")
	var selection_color := Color.WHITE
	
	signal changed
	
	func _init() -> void:
		default_node = preload("uid://c3hsdtwaq6jig").instantiate()
		default_node.hide()
		EditorInterface.get_base_control().add_child(default_node)
		
		default_connection = preload("uid://b64kn0iru4hto").instantiate()
		default_connection.hide()
		EditorInterface.get_base_control().add_child(default_connection)
	
	func _to_string() -> String:
		return "MindGraph@%s" % name
