/*
 * MyLink LaunchBar Action
 * Full CRUD (增、删、查、改) integration for MyLink:
 * - Direct invocation (Enter): captures active app item, lists its linked items, buffer link actions, pinned & recent items
 * - Send 1 file/folder (Tab): lists all items linked to that file + buffer/link/rename/tag/delete operations
 * - Send 2+ files/folders (Tab): links them together in one keystroke
 * - Text input (Space): if URL -> registers & links to current window or buffer; otherwise -> searches all tracked items & expands CRUD submenus
 */

function resolveBinaryPath() {
    var candidates = [
        '/Users/jkhnfk/Softsyn/My_Link/dist/bin/mylink',
        LaunchBar.homeDirectory + '/.local/bin/mylink',
        '/Applications/MyLink.app/Contents/Resources/bin/mylink',
        LaunchBar.homeDirectory + '/Applications/MyLink.app/Contents/Resources/bin/mylink',
        '/Users/jkhnfk/Softsyn/My_Link/dist/MyLink.app/Contents/Resources/bin/mylink',
        '/Users/jkhnfk/Softsyn/My_Link/.build/release/mylink',
        '/Users/jkhnfk/Softsyn/My_Link/.build/debug/mylink',
        '/usr/local/bin/mylink'
    ];
    for (var i = 0; i < candidates.length; i++) {
        if (File.exists(candidates[i])) {
            return candidates[i];
        }
    }
    return candidates[0];
}

function execMyLink(args) {
    var bin = resolveBinaryPath();
    if (!File.exists(bin)) {
        LaunchBar.alert('未找到 mylink 可执行文件', '请先在 /Users/jkhnfk/Softsyn/My_Link 运行 ./Scripts/build_and_install.sh');
        return null;
    }
    var callArgs = [bin].concat(args);
    var out = LaunchBar.execute.apply(LaunchBar, callArgs);
    if (!out || out.trim() === '') {
        return null;
    }
    try {
        return JSON.parse(out);
    } catch (e) {
        return { rawOutput: out.trim() };
    }
}

function iconForKind(kind) {
    switch (kind) {
        case 'file': return 'font-awesome:fa-file-text-o';
        case 'folder': return 'font-awesome:fa-folder-open';
        case 'web': return 'com.apple.Safari';
        case 'mail': return 'com.apple.mail';
        case 'devonthink': return 'com.devon-technologies.think';
        case 'zotero': return 'org.zotero.zotero';
        case 'bibdesk': return 'edu.ucsd.cs.mmccrack.bibdesk';
        case 'bookends': return 'com.sonnysoftware.bookends2';
        case 'notes': return 'com.apple.Notes';
        case 'obsidian': return 'md.obsidian';
        default: return 'font-awesome:fa-link';
    }
}

function promptInputDialog(promptText, defaultValue) {
    var safePrompt = promptText.replace(/\\/g, '\\\\').replace(/"/g, '\\"');
    var safeDefault = (defaultValue || '').replace(/\\/g, '\\\\').replace(/"/g, '\\"');
    var script = 'text returned of (display dialog "' + safePrompt + '" default answer "' + safeDefault + '" with title "MyLink")';
    var res = LaunchBar.execute('/usr/bin/osascript', '-e', script);
    if (res === undefined || res === null) return null;
    // osascript appends trailing newline
    var trimmed = res.replace(/\r?\n$/, '');
    return trimmed;
}

// ============================================================================
// 1. Default Invocation (No Arguments): Capture Current Window + Dashboard
// ============================================================================
function run(argument) {
    if (argument !== undefined && argument !== '') {
        return runWithString(String(argument));
    }

    var results = [];
    var currentRes = execMyLink(['links', '--current', '--json']);

    if (currentRes && !currentRes.error && (currentRes.anchor || currentRes.capturedContext)) {
        var ctx = currentRes.capturedContext;
        var anchor = currentRes.anchor;
        var buf = currentRes.hookBuffer;
        var target = anchor ? anchor.id : (ctx.filePath || ctx.uri);
        var displayTitle = anchor ? anchor.title : ctx.title;
        var neighbors = currentRes.neighbors || [];

        // Header item for current window context
        results.push({
            title: '当前窗口: ' + displayTitle,
            subtitle: (ctx ? '[' + ctx.appName + '] ' : '') + (ctx ? (ctx.filePath || ctx.uri) : anchor.rawURI),
            badge: neighbors.length + ' 个关联',
            icon: anchor ? iconForKind(anchor.kind) : 'font-awesome:fa-crosshairs',
            children: buildTargetActionMenu(target, displayTitle, anchor, neighbors, buf)
        });

        // Quick 2-step link action right at top if Hook Buffer has a different item!
        if (buf && (!anchor || buf.itemID !== anchor.id) && buf.rawURI !== (ctx ? ctx.uri : '')) {
            results.push({
                title: '⚡ 与暂存项「' + buf.title + '」建立双向关联',
                subtitle: '将当前「' + displayTitle + '」与「' + buf.title + '」关联',
                icon: 'font-awesome:fa-exchange',
                action: 'performCommand',
                actionArgument: JSON.stringify({
                    op: 'link_with_title',
                    targetA: target,
                    titleA: displayTitle,
                    targetB: buf.itemID
                }),
                actionReturnsItems: true
            });
        }

        // Quick buffer action (like Hookmark Cmd+C)
        results.push({
            title: '暂存当前项并复制 Markdown 链接',
            subtitle: '暂存「' + displayTitle + '」以便切到另一文件/网页/邮件建立关联',
            icon: 'font-awesome:fa-paperclip',
            action: 'performCommand',
            actionArgument: JSON.stringify({
                op: 'buffer_and_copy',
                target: target,
                title: displayTitle
            }),
            actionRunsInBackground: false
        });

        // List all directly linked neighbors right at root level for 1-keystroke opening!
        for (var i = 0; i < neighbors.length; i++) {
            results.push(formatNeighborRow(neighbors[i], anchor ? anchor.id : target, displayTitle));
        }
    }

    // Browse / Search all starred & recent items
    var searchRes = execMyLink(['search', '--limit', '30', '--json']);
    if (searchRes && searchRes.items) {
        if (searchRes.hookBuffer && results.length === 0) {
            results.push({
                title: '当前暂存项: ' + searchRes.hookBuffer.title,
                subtitle: '按回车清空暂存区',
                icon: 'font-awesome:fa-paperclip',
                action: 'performCommand',
                actionArgument: JSON.stringify({ op: 'clear_buffer' })
            });
        }

        for (var j = 0; j < searchRes.items.length; j++) {
            var entry = searchRes.items[j];
            results.push(formatCatalogItemRow(entry.item, entry.linkCount, searchRes.hookBuffer));
        }
    }

    // Utility items at bottom
    results.push({
        title: '呼出 MyLink 悬浮关联窗 (HUD)',
        subtitle: '打开原生悬浮窗支持拖拽文件与实时过滤',
        icon: 'font-awesome:fa-window-restore',
        url: 'mylink://hud'
    });
    results.push({
        title: '立即同步 iCloud 并自检修复改名/移动文件',
        subtitle: '合并多台 Mac 数据并自动更新被移动或改名的文件路径',
        icon: 'font-awesome:fa-refresh',
        action: 'performCommand',
        actionArgument: JSON.stringify({ op: 'sync_and_heal' })
    });

    return results;
}

// ============================================================================
// 2. Files / Folders Sent via Tab (`runWithPaths`)
// ============================================================================
function runWithPaths(paths) {
    if (!paths || paths.length === 0) {
        return run();
    }

    // Multi-select shortcut: selecting 2+ files in LaunchBar and sending to MyLink links them all!
    if (paths.length >= 2) {
        var first = paths[0];
        var linkedCount = 0;
        for (var i = 1; i < paths.length; i++) {
            var res = execMyLink(['link', first, paths[i], '--json']);
            if (res && res.ok) linkedCount++;
        }
        LaunchBar.displayNotification({
            title: 'MyLink 批量关联成功',
            string: '已将「' + first.split('/').pop() + '」与其余 ' + linkedCount + ' 个文件建立双向关联'
        });
        return inspectTarget(first);
    }

    return inspectTarget(paths[0]);
}

// ============================================================================
// 3. String / URL Sent via Space (`runWithString`)
// ============================================================================
function runWithString(query) {
    var trimmed = (query || '').trim();
    if (trimmed === '') {
        return run();
    }

    var isURLOrPath = /^[a-zA-Z][a-zA-Z0-9+.-]*:\/\//.test(trimmed) || trimmed.indexOf('/') === 0 || trimmed.indexOf('~/') === 0;
    if (isURLOrPath) {
        var items = [];
        var currentRes = execMyLink(['current', '--json']);
        var bufRes = execMyLink(['buffer', '--status', '--json']);

        if (currentRes && currentRes.context) {
            var ctx = currentRes.context;
            items.push({
                title: '与当前窗口「' + ctx.title + '」建立关联',
                subtitle: trimmed,
                icon: 'font-awesome:fa-exchange',
                action: 'performCommand',
                actionArgument: JSON.stringify({
                    op: 'link_with_title',
                    targetA: ctx.filePath || ctx.uri,
                    titleA: ctx.title,
                    targetB: trimmed
                }),
                actionReturnsItems: true
            });
        }

        if (bufRes && bufRes.itemID) {
            items.push({
                title: '与暂存项「' + bufRes.title + '」建立关联',
                subtitle: trimmed,
                icon: 'font-awesome:fa-link',
                action: 'performCommand',
                actionArgument: JSON.stringify({
                    op: 'link',
                    targetA: bufRes.itemID,
                    targetB: trimmed
                }),
                actionReturnsItems: true
            });
        }

        items.push({
            title: '登记此项目到 MyLink 并设为暂存项',
            subtitle: trimmed,
            icon: 'font-awesome:fa-plus-circle',
            action: 'performCommand',
            actionArgument: JSON.stringify({
                op: 'buffer_and_copy',
                target: trimmed
            })
        });

        items.push({
            title: '查看此地址已有的关联项目',
            subtitle: trimmed,
            icon: 'font-awesome:fa-search',
            action: 'performCommand',
            actionArgument: JSON.stringify({
                op: 'inspect',
                target: trimmed
            }),
            actionReturnsItems: true
        });

        return items;
    }

    // Otherwise search tracked items
    var res = execMyLink(['search', trimmed, '--limit', '50', '--json']);
    var out = [];
    if (res && res.items && res.items.length > 0) {
        for (var i = 0; i < res.items.length; i++) {
            out.push(formatCatalogItemRow(res.items[i].item, res.items[i].linkCount, res.hookBuffer));
        }
    } else {
        out.push({
            title: '未找到包含「' + trimmed + '」的项目',
            subtitle: '提示：可直接输入完整 URL 或通过 Tab 发送文件以添加新项目',
            icon: 'font-awesome:fa-info-circle'
        });
    }
    return out;
}

// ============================================================================
// Inspection & Row Builders (Full CRUD Submenus)
// ============================================================================
function inspectTarget(target) {
    var res = execMyLink(['links', target, '--json']);
    if (!res) return [];

    var anchor = res.anchor;
    var buf = res.hookBuffer;
    var neighbors = res.neighbors || [];
    var displayTitle = anchor ? anchor.title : target.split('/').pop();
    var out = [];

    if (buf && (!anchor || buf.itemID !== anchor.id)) {
        out.push({
            title: '⚡ 与暂存项「' + buf.title + '」建立双向关联',
            subtitle: displayTitle + ' ↔ ' + buf.title,
            icon: 'font-awesome:fa-exchange',
            action: 'performCommand',
            actionArgument: JSON.stringify({
                op: 'link',
                targetA: target,
                targetB: buf.itemID
            }),
            actionReturnsItems: true
        });
    }

    // All linked items right at top for instant jump
    for (var i = 0; i < neighbors.length; i++) {
        out.push(formatNeighborRow(neighbors[i], anchor ? anchor.id : target, displayTitle));
    }

    // CRUD Operations menu items
    var menuItems = buildTargetActionMenu(anchor ? anchor.id : target, displayTitle, anchor, neighbors, buf);
    for (var m = 0; m < menuItems.length; m++) {
        out.push(menuItems[m]);
    }

    return out;
}

function formatNeighborRow(neighbor, anchorID, anchorTitle) {
    var item = neighbor.item;
    var edge = neighbor.edge;
    var badge = edge.label ? edge.label : item.kind;

    var subActions = [
        {
            title: '打开「' + item.title + '」',
            subtitle: neighbor.resolvedPath || item.rawURI,
            icon: 'font-awesome:fa-external-link',
            action: 'performCommand',
            actionArgument: JSON.stringify({ op: 'open', target: item.id })
        },
        {
            title: '跳转到「' + item.title + '」的关联列表',
            subtitle: '浏览与管理该项目的所有关联',
            icon: 'font-awesome:fa-sitemap',
            action: 'performCommand',
            actionArgument: JSON.stringify({ op: 'inspect', target: item.id }),
            actionReturnsItems: true
        },
        {
            title: '修改此关联的关系标签…',
            subtitle: '当前关系标签: ' + (edge.label || '(无)'),
            icon: 'font-awesome:fa-tag',
            action: 'performCommand',
            actionArgument: JSON.stringify({
                op: 'edit_edge_label',
                itemA: anchorID,
                itemB: item.id,
                currentLabel: edge.label || ''
            }),
            actionReturnsItems: true
        },
        {
            title: '复制永久 Markdown 链接并暂存',
            subtitle: '防文件改名/移动的 Markdown 链接',
            icon: 'font-awesome:fa-clipboard',
            action: 'performCommand',
            actionArgument: JSON.stringify({ op: 'buffer_and_copy', target: item.id })
        },
        {
            title: '解除与「' + anchorTitle + '」的关联',
            subtitle: '仅移除两者之间的连接，不删除文件或记录',
            icon: 'font-awesome:fa-chain-broken',
            action: 'performCommand',
            actionArgument: JSON.stringify({
                op: 'unlink',
                targetA: anchorID,
                targetB: item.id
            }),
            actionReturnsItems: true
        }
    ];

    var row = {
        title: item.title,
        subtitle: neighbor.resolvedPath || item.rawURI,
        badge: badge,
        icon: iconForKind(item.kind),
        action: 'performCommand',
        actionArgument: JSON.stringify({ op: 'open', target: item.id }),
        children: subActions
    };

    if (neighbor.resolvedPath && File.exists(neighbor.resolvedPath)) {
        row.path = neighbor.resolvedPath;
    }
    return row;
}

function formatCatalogItemRow(item, linkCount, hookBuffer) {
    var prefix = item.isPinned ? '★ ' : '';
    var row = {
        title: prefix + item.title,
        subtitle: item.portablePath || item.rawURI,
        badge: linkCount > 0 ? (linkCount + ' 关联') : item.kind,
        icon: iconForKind(item.kind),
        action: 'performCommand',
        actionArgument: JSON.stringify({ op: 'inspect', target: item.id }),
        actionReturnsItems: true
    };
    return row;
}

function buildTargetActionMenu(target, displayTitle, anchor, neighbors, hookBuffer) {
    var actions = [];

    actions.push({
        title: '暂存此项目并复制 Markdown 链接',
        subtitle: '用于与其它文件/网页/邮件建立关联',
        icon: 'font-awesome:fa-paperclip',
        action: 'performCommand',
        actionArgument: JSON.stringify({
            op: 'buffer_and_copy',
            target: target,
            title: displayTitle
        })
    });

    actions.push({
        title: '选择已有项目与「' + displayTitle + '」建立关联…',
        subtitle: '从已登记的项目中挑选一项直接连接',
        icon: 'font-awesome:fa-plus',
        action: 'performCommand',
        actionArgument: JSON.stringify({
            op: 'pick_existing_to_link',
            anchorTarget: target,
            anchorTitle: displayTitle
        }),
        actionReturnsItems: true
    });

    actions.push({
        title: '打开此项目',
        subtitle: anchor ? anchor.rawURI : target,
        icon: 'font-awesome:fa-external-link',
        action: 'performCommand',
        actionArgument: JSON.stringify({ op: 'open', target: target })
    });

    if (anchor) {
        actions.push({
            title: anchor.isPinned ? '取消星标收藏 (☆)' : '设为星标收藏 (★)',
            icon: 'font-awesome:fa-star',
            action: 'performCommand',
            actionArgument: JSON.stringify({
                op: 'toggle_pin',
                target: anchor.id,
                pin: !anchor.isPinned
            }),
            actionReturnsItems: true
        });

        actions.push({
            title: '重命名项目标题…',
            subtitle: '当前标题: ' + anchor.title,
            icon: 'font-awesome:fa-pencil',
            action: 'performCommand',
            actionArgument: JSON.stringify({
                op: 'edit_title',
                target: anchor.id,
                currentTitle: anchor.title
            }),
            actionReturnsItems: true
        });

        actions.push({
            title: '编辑标签 (逗号分隔)…',
            subtitle: '当前标签: ' + ((anchor.tags && anchor.tags.length > 0) ? anchor.tags.join(', ') : '(无)'),
            icon: 'font-awesome:fa-tags',
            action: 'performCommand',
            actionArgument: JSON.stringify({
                op: 'edit_tags',
                target: anchor.id,
                currentTags: (anchor.tags || []).join(', ')
            }),
            actionReturnsItems: true
        });

        actions.push({
            title: '编辑备注…',
            subtitle: anchor.notes ? anchor.notes : '(无备注)',
            icon: 'font-awesome:fa-sticky-note-o',
            action: 'performCommand',
            actionArgument: JSON.stringify({
                op: 'edit_notes',
                target: anchor.id,
                currentNotes: anchor.notes || ''
            }),
            actionReturnsItems: true
        });

        actions.push({
            title: '在 MyLink 主窗口中查看详情',
            subtitle: anchor.inspectURL || ('mylink://show/' + anchor.id),
            icon: 'font-awesome:fa-window-maximize',
            url: 'mylink://show/' + anchor.id
        });

        actions.push({
            title: '删除此项目及其所有关联记录…',
            subtitle: '仅删除关联记录，不会删除磁盘上的原始文件',
            icon: 'font-awesome:fa-trash',
            action: 'performCommand',
            actionArgument: JSON.stringify({
                op: 'delete_item',
                target: anchor.id,
                title: anchor.title
            })
        });
    }

    return actions;
}

// ============================================================================
// Command Dispatcher (`performCommand`)
// ============================================================================
function performCommand(argJSON) {
    var payload = JSON.parse(argJSON);
    switch (payload.op) {
        case 'open':
            execMyLink(['open', payload.target, '--json']);
            LaunchBar.hide();
            return;

        case 'inspect':
            return inspectTarget(payload.target);

        case 'buffer_and_copy': {
            var args = ['buffer', payload.target, '--copy', '--json'];
            if (payload.title) {
                args.push('--title', payload.title);
            }
            var res = execMyLink(args);
            if (res && res.title) {
                LaunchBar.displayNotification({
                    title: '已暂存并复制 Markdown 链接',
                    string: res.title
                });
            }
            LaunchBar.hide();
            return;
        }

        case 'clear_buffer':
            execMyLink(['buffer', '--clear', '--json']);
            LaunchBar.displayNotification({ title: 'MyLink', string: '已清空关联暂存区' });
            return;

        case 'link':
            execMyLink(['link', payload.targetA, payload.targetB, '--json']);
            LaunchBar.displayNotification({ title: 'MyLink 关联已建立', string: '双向关联创建成功' });
            return inspectTarget(payload.targetA);

        case 'link_with_title': {
            var lArgs = ['link', payload.targetA, payload.targetB, '--json'];
            if (payload.titleA) lArgs.push('--title-a', payload.titleA);
            var lRes = execMyLink(lArgs);
            if (lRes && lRes.itemA) {
                LaunchBar.displayNotification({
                    title: 'MyLink 关联已建立',
                    string: lRes.itemA.title + ' ↔ ' + lRes.itemB.title
                });
                return inspectTarget(lRes.itemA.id);
            }
            return inspectTarget(payload.targetA);
        }

        case 'pick_existing_to_link': {
            var catalog = execMyLink(['search', '--limit', '80', '--json']);
            var choices = [];
            if (catalog && catalog.items) {
                for (var i = 0; i < catalog.items.length; i++) {
                    var cand = catalog.items[i].item;
                    if (cand.id === payload.anchorTarget) continue;
                    choices.push({
                        title: '关联到: ' + cand.title,
                        subtitle: cand.portablePath || cand.rawURI,
                        icon: iconForKind(cand.kind),
                        action: 'performCommand',
                        actionArgument: JSON.stringify({
                            op: 'link_with_title',
                            targetA: payload.anchorTarget,
                            titleA: payload.anchorTitle,
                            targetB: cand.id
                        }),
                        actionReturnsItems: true
                    });
                }
            }
            return choices;
        }

        case 'unlink':
            execMyLink(['unlink', payload.targetA, payload.targetB, '--json']);
            LaunchBar.displayNotification({ title: 'MyLink', string: '已解除关联' });
            return inspectTarget(payload.targetA);

        case 'toggle_pin':
            execMyLink(['update', payload.target, payload.pin ? '--pin' : '--unpin', '--json']);
            return inspectTarget(payload.target);

        case 'edit_title': {
            var newTitle = promptInputDialog('输入新的项目标题：', payload.currentTitle);
            if (newTitle !== null && newTitle.trim() !== '') {
                execMyLink(['update', payload.target, '--title', newTitle.trim(), '--json']);
            }
            return inspectTarget(payload.target);
        }

        case 'edit_tags': {
            var newTags = promptInputDialog('输入项目标签（多个标签用逗号分隔）：', payload.currentTags);
            if (newTags !== null) {
                execMyLink(['update', payload.target, '--tags', newTags, '--json']);
            }
            return inspectTarget(payload.target);
        }

        case 'edit_notes': {
            var newNotes = promptInputDialog('输入项目备注：', payload.currentNotes);
            if (newNotes !== null) {
                execMyLink(['update', payload.target, '--notes', newNotes, '--json']);
            }
            return inspectTarget(payload.target);
        }

        case 'edit_edge_label': {
            var newLabel = promptInputDialog('输入两项目之间的关系标签（如：引用、附件、邮件、批注）：', payload.currentLabel);
            if (newLabel !== null) {
                execMyLink(['update', payload.itemA, '--with', payload.itemB, '--edge-label', newLabel.trim(), '--json']);
            }
            return inspectTarget(payload.itemA);
        }

        case 'delete_item': {
            var btn = LaunchBar.alert('确认删除项目关联记录？', '将从 MyLink 中删除「' + payload.title + '」及其所有关联关系（不会删除磁盘上的原始文件）。', '删除', '取消');
            if (btn === 0) {
                execMyLink(['delete', payload.target, '--json']);
                LaunchBar.displayNotification({ title: 'MyLink', string: '已删除「' + payload.title + '」' });
            }
            LaunchBar.hide();
            return;
        }

        case 'sync_and_heal': {
            var heal = execMyLink(['heal', '--json']);
            var sync = execMyLink(['sync', '--json']);
            var relocated = (heal && heal.relocated) ? heal.relocated : 0;
            var total = (sync && sync.totalActiveItems) ? sync.totalActiveItems : 0;
            LaunchBar.displayNotification({
                title: 'MyLink 同步与自检完成',
                string: '共 ' + total + ' 个项目，自动修复改名/移动文件 ' + relocated + ' 个'
            });
            LaunchBar.hide();
            return;
        }
    }
}
