import 'dart:async';

import 'package:flutter/material.dart';

import 'manual_order.dart';

/// 分组视图里，卡片右上角「…」的菜单。
///
/// 调顺序的四项收在「移动」子菜单里——全摊在外面菜单太长（用户提的）。
/// 「搬到别的看板」不收进去：它是把卡片搬走、还会清空标签，和列内调顺序
/// 不是一回事，挨在一起容易点错。
///
/// 用 MenuAnchor 而不是 PopupMenuButton：后者不支持子菜单。电脑上鼠标移到
/// 「移动」就展开，手机上点一下展开。
class GroupedCardMenu extends StatelessWidget {
  final Color color;

  /// 上面 / 下面还有没有卡可以越过。
  final bool canMoveUp;
  final bool canMoveDown;
  final ValueChanged<CardMove> onMove;

  final VoidCallback onOpen;
  final VoidCallback onEditTags;
  final VoidCallback onMoveToBoard;
  final VoidCallback onArchive;

  const GroupedCardMenu({
    super.key,
    required this.color,
    required this.canMoveUp,
    required this.canMoveDown,
    required this.onMove,
    required this.onOpen,
    required this.onEditTags,
    required this.onMoveToBoard,
    required this.onArchive,
  });

  @override
  Widget build(BuildContext context) {
    // 焦点上，把整个菜单挂到卡片**外面**去。
    //
    // 默认菜单项算是卡片 InkWell 的下级，它们拿到焦点，卡片就跟着亮起
    // 「有焦点」的灰色。选中一项后菜单当场拆掉，焦点不是一级级交还的，
    // 卡片收不到「焦点没了」的通知，就一直灰着——用过几张灰几张。
    return Focus(
      parentNode: FocusScope.of(context),
      canRequestFocus: false,
      skipTraversal: true,
      child: MenuAnchor(
        menuChildren: [
          MenuItemButton(onPressed: onOpen, child: const Text('打开详情')),
          MenuItemButton(onPressed: onEditTags, child: const Text('改标签')),
          _MoveSubmenu(
            canMoveUp: canMoveUp,
            canMoveDown: canMoveDown,
            onMove: onMove,
          ),
          MenuItemButton(
            onPressed: onMoveToBoard,
            child: const Text('搬到别的看板…'),
          ),
          const Divider(height: 9),
          MenuItemButton(onPressed: onArchive, child: const Text('收进干草仓库')),
        ],
        builder: (context, controller, _) => IconButton(
          onPressed: () =>
              controller.isOpen ? controller.close() : controller.open(),
          padding: EdgeInsets.zero,
          iconSize: 15,
          style: IconButton.styleFrom(
            minimumSize: Size.zero,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          icon: Icon(Icons.more_horiz, color: color),
        ),
      ),
    );
  }
}

/// 「移动 ▸」那一项。
class _MoveSubmenu extends StatefulWidget {
  final bool canMoveUp;
  final bool canMoveDown;
  final ValueChanged<CardMove> onMove;

  const _MoveSubmenu({
    required this.canMoveUp,
    required this.canMoveDown,
    required this.onMove,
  });

  @override
  State<_MoveSubmenu> createState() => _MoveSubmenuState();
}

class _MoveSubmenuState extends State<_MoveSubmenu> {
  final _controller = _ClickKeepsOpenController();

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerUp: (_) => _controller.ignoreCloseFromThisClick(),
      child: SubmenuButton(
        controller: _controller,
        // 列里只有这一张时四项全用不了，「移动」本身置灰（子项为空时
        // SubmenuButton 就是灰的），省得点开看一排灰字。
        menuChildren: [
          if (widget.canMoveUp || widget.canMoveDown)
            for (final how in CardMove.values)
              MenuItemButton(
                onPressed: (how.upward ? widget.canMoveUp : widget.canMoveDown)
                    ? () => widget.onMove(how)
                    : null,
                child: Text(how.label),
              ),
        ],
        child: const Text('移动'),
      ),
    );
  }
}

/// 点击只会把子菜单打开，不会收起来。
///
/// SubmenuButton 点一下是切换开关，而鼠标移上去就已经打开了，于是电脑上
/// 点「移动」看到的是它**收起来**——像是点不开。这里把点击引起的那次关闭
/// 忽略掉。移到别的项、点别处的关闭照常。
class _ClickKeepsOpenController extends MenuController {
  bool _ignoring = false;

  /// 抬手事件先到这里，按钮的点击回调紧接着在同一轮里执行；微任务在这轮
  /// 之后才跑，所以只挡得住这一次点击，挡不到后面正常的关闭。
  void ignoreCloseFromThisClick() {
    _ignoring = true;
    scheduleMicrotask(() => _ignoring = false);
  }

  @override
  void close() {
    if (!_ignoring) super.close();
  }
}
