import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/theme/tokens.dart';
import '../../../../core/widgets/common_widgets.dart';
import '../../../collection/data/collection_repository.dart';
import '../../../collection/domain/mofi_models.dart';
import '../../../collection/presentation/widgets/mofi_detail_sheet.dart';
import '../../../eggs/data/hatch_share_service.dart';
import 'plaza_layout.dart';
import 'plaza_share.dart';

/// ホームを開いて最初に見える「広場」（オーナー要望・承認 2026-12-04）。
///
/// ファンタジー世界の背景を画面いっぱいに敷き、これまでに孵化した Mofi を草原に立たせる。
/// SNS でシェアしたくなる1枚にするのが目的。
///   * 背景は横に約1.8画面分あり、左右にスワイプして見渡せる（開いたときは城の側）。
///   * キャラは奥ほど小さく、足元に薄い影。タップでその子の図鑑の詳細が開く。
///   * 12匹より多いときは最近仲間になった子を優先し、全員は「Mofi ◯匹」から図鑑で見る。
///   * 0匹のときは「孵化すると集まってくる」説明と、たまごタブへのボタン。
///   * 下にスクロールすると、卵のパネル・きのうの結果などが続く。
class HomePlaza extends ConsumerStatefulWidget {
  const HomePlaza({
    super.key,
    required this.height,
    required this.topBar,
    required this.canHatch,
    required this.onOpenEggs,
    required this.onOpenCollection,
  });

  /// 広場の高さ（＝ホームを開いたときに見える高さ）。
  final double height;

  /// 上に重ねる「Moffy」とポイント（今のホームと同じもの）。
  final Widget topBar;

  /// 孵化できる卵があるか。あれば「孵化できます」の札を出す（気づかずに放置されないように）。
  final bool canHatch;
  final VoidCallback onOpenEggs;
  final VoidCallback onOpenCollection;

  @override
  ConsumerState<HomePlaza> createState() => _HomePlazaState();
}

class _HomePlazaState extends ConsumerState<HomePlaza> {
  ScrollController? _scroll;
  double? _scrollFor;
  bool _sharing = false;

  @override
  void dispose() {
    _scroll?.dispose();
    super.dispose();
  }

  /// 横スクロールの controller。開いたときに城の側を見せるため、
  /// 広場の幅が決まってから初期位置つきで作る（幅が変わったら作り直す）。
  ScrollController _controllerFor(_PlazaGeometry g) {
    if (_scroll == null || _scrollFor != g.worldWidth) {
      final old = _scroll;
      _scroll = ScrollController(initialScrollOffset: g.initialOffset);
      _scrollFor = g.worldWidth;
      if (old != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
      }
    }
    return _scroll!;
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(collectionStateProvider);
    final collection = async.valueOrNull;
    // 読み込みに失敗して前の値も無いとき（読み込み中とは区別する。区別しないと、
    // 失敗したまま「誰もいない広場」に見え続ける / Codex レビュー 2026-12-04）。
    final loadFailed = async.hasError && !async.hasValue;
    final residents = collection == null
        ? const <MofiDexEntry>[]
        : PlazaLayout.pickResidents(collection.entries);
    final stage2Count = collection?.evolveStage2Count ?? 3;

    return SizedBox(
      height: widget.height,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final g = _PlazaGeometry(constraints.maxWidth, widget.height);
          final controller = _controllerFor(g);
          final placed = PlazaLayout.place(
            residents,
            imageHeight: g.imageHeight,
            stage2Count: stage2Count,
          );
          return Stack(
            children: [
              Positioned.fill(
                child: SingleChildScrollView(
                  key: const Key('plaza-scroll'),
                  scrollDirection: Axis.horizontal,
                  controller: controller,
                  physics: const ClampingScrollPhysics(),
                  child: SizedBox(
                    width: g.contentWidth,
                    height: widget.height,
                    child: Stack(
                      children: [
                        Positioned(
                          left: g.worldLeft,
                          top: g.imageTop,
                          width: g.worldWidth,
                          height: g.imageHeight,
                          child: Image.asset(
                            PlazaLayout.backgroundAsset,
                            fit: BoxFit.fill,
                            filterQuality: FilterQuality.medium,
                            // 表示解像度でデコードする（フルサイズの常駐を避ける）。
                            cacheHeight: (g.imageHeight *
                                    MediaQuery.devicePixelRatioOf(context))
                                .round(),
                            errorBuilder: (context, error, stack) =>
                                const ColoredBox(color: AppColors.successSoft),
                          ),
                        ),
                        for (final p in placed)
                          _sprite(
                            p,
                            Offset(g.worldLeft, g.imageTop),
                            stage2Count,
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              // 上端は地色へ溶かし、「Moffy」とポイントを読みやすくする。
              const Positioned(
                left: 0,
                right: 0,
                top: 0,
                height: 150,
                child: IgnorePointer(child: _Fade(fromTop: true)),
              ),
              // 下端も地色へ溶かし、下に続くカードへ自然につなぐ。
              const Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: 64,
                child: IgnorePointer(child: _Fade(fromTop: false)),
              ),
              Positioned(
                left: AppSpace.lg,
                right: AppSpace.lg,
                top: AppSpace.lg,
                child: Column(
                  children: [
                    widget.topBar,
                    const SizedBox(height: AppSpace.sm),
                    _chips(
                      collection,
                      residents,
                      stage2Count,
                      g,
                      loadFailed: loadFailed,
                    ),
                  ],
                ),
              ),
              if (collection != null && collection.isEmpty)
                Align(
                  alignment: const Alignment(0, 0.40),
                  child: _EmptyPlazaCard(onOpenEggs: widget.onOpenEggs),
                ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 30,
                child: Center(child: _ScrollTrack(controller: controller)),
              ),
              const Positioned(
                left: 0,
                right: 0,
                bottom: AppSpace.sm,
                child: _ScrollHint(),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _chips(
    CollectionState? c,
    List<MofiDexEntry> residents,
    int stage2Count,
    _PlazaGeometry g, {
    required bool loadFailed,
  }) {
    return SizedBox(
      height: 36,
      child: Row(
        children: [
          if (widget.canHatch)
            _PlazaChip(
              key: const Key('plaza-hatch-chip'),
              icon: Icons.egg_rounded,
              label: '孵化できます',
              highlight: true,
              onTap: widget.onOpenEggs,
            ),
          const Spacer(),
          if (loadFailed)
            _PlazaChip(
              key: const Key('plaza-retry-chip'),
              icon: Icons.refresh_rounded,
              label: 'Mofiを読み込み直す',
              onTap: () => ref.invalidate(collectionStateProvider),
            ),
          if (c != null && !c.isEmpty) ...[
            _PlazaChip(
              key: const Key('plaza-count-chip'),
              label: 'Mofi ${c.discoveredCount}匹',
              onTap: widget.onOpenCollection,
            ),
            const SizedBox(width: AppSpace.sm),
            _ShareButton(
              busy: _sharing,
              onTap: () => _share(c, residents, stage2Count, g),
            ),
          ],
        ],
      ),
    );
  }

  /// [origin] は広場の中での絵の左上。
  Widget _sprite(PlacedMofi p, Offset origin, int stage2Count) {
    final frame = p.frame.shift(origin);
    final content = p.content.shift(origin);
    final name = p.entry.species.nameForStage(p.stage);
    final s = p.shadowSize;
    // 足元の影（枠の左上が原点）。
    final shadow = Rect.fromCenter(
      center: p.feet - p.frame.topLeft,
      width: s.width,
      height: s.height,
    );
    return Positioned.fromRect(
      rect: frame,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: IgnorePointer(
              child: Image.asset(
                PlazaLayout.spriteAsset(p.spriteKey),
                fit: BoxFit.fill,
                filterQuality: FilterQuality.medium,
                // 絵が読み込めてから、影と一緒にふわっと出す（初回は読み込みに時間が
                // かかり、影だけが先に草原に浮いて見えた / Web プレビューで確認 2026-12-04）。
                frameBuilder: (context, child, frameNo, wasSync) =>
                    AnimatedOpacity(
                  opacity: frameNo == null && !wasSync ? 0 : 1,
                  duration: const Duration(milliseconds: 250),
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Positioned.fromRect(
                        rect: shadow,
                        child: const _GroundShadow(),
                      ),
                      Positioned.fill(child: child),
                    ],
                  ),
                ),
                // 色違いの絵が無いときは通常の絵（無ければ何も出さない）。
                errorBuilder: (context, error, stack) => p.entry.isShiny
                    ? Image.asset(
                        PlazaLayout.spriteAsset(
                          p.spriteKey.replaceAll('_shiny', ''),
                        ),
                        fit: BoxFit.fill,
                        errorBuilder: (c, e, s) => const SizedBox.shrink(),
                      )
                    : const SizedBox.shrink(),
              ),
            ),
          ),
          // 当たり判定は絵の部分だけ（透明な余白で後ろの子のタップを奪わない）。
          Positioned(
            left: content.left - frame.left,
            top: content.top - frame.top,
            width: content.width,
            height: content.height,
            child: Semantics(
              button: true,
              label: '$name の詳細',
              child: GestureDetector(
                key: ValueKey('plaza-mofi-${p.entry.dexKey}'),
                behavior: HitTestBehavior.opaque,
                onTap: () => showMofiDetailSheet(
                  context,
                  entry: p.entry,
                  stage2Count: stage2Count,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _share(
    CollectionState collection,
    List<MofiDexEntry> residents,
    int stage2Count,
    _PlazaGeometry g,
  ) async {
    if (_sharing) return;
    final mode = await showModalBottomSheet<PlazaShareMode>(
      context: context,
      useRootNavigator: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (_) => const _ShareModeSheet(),
    );
    if (mode == null || !mounted) return;
    // いま見えている範囲（絵の座標）。押した時点のスクロール位置で決める。
    final offset = _scroll?.hasClients == true ? _scroll!.offset : g.initialOffset;
    final window =
        mode == PlazaShareMode.whole ? null : g.visibleWindow(offset);
    final shareService = ref.read(hatchShareServiceProvider);
    final messenger = ScaffoldMessenger.maybeOf(context);
    setState(() => _sharing = true);
    try {
      final bytes = await renderPlazaShareImage(
        residents: residents,
        stage2Count: stage2Count,
        mofiCount: collection.discoveredCount,
        window: window,
      );
      final ok = await shareService.shareHatch(
        text: buildPlazaShareText(collection.discoveredCount),
        subject: 'Moffy',
        imageBytes: bytes,
      );
      if (!ok) {
        messenger?.showSnackBar(
          const SnackBar(content: Text('シェアできませんでした。もう一度お試しください。')),
        );
      }
    } finally {
      if (mounted) setState(() => _sharing = false);
    }
  }
}

/// 広場の寸法。背景の絵は高さを広場に合わせ、画面より狭いときだけ幅に合わせる（下端そろえ）。
///
/// 横向き・横長の窓（iPhone は横向きにも回る・Web/タブレット）では、幅に合わせて
/// 拡大しすぎると上が大きく切れ、奥の子が見える範囲の外に出る（Codex レビュー 2026-12-04）。
/// そこで拡大は「草原と奥の山（絵の高さの下側 [_visibleBand]）が収まる」ところで止め、
/// それでも幅が余るときは絵を真ん中に置き、左右は地色にする。
class _PlazaGeometry {
  _PlazaGeometry(this.viewWidth, double height)
      : imageHeight = _imageHeightFor(viewWidth, height),
        _height = height;

  final double viewWidth;
  final double imageHeight;
  final double _height;

  /// 必ず見せたい絵の下側の割合（奥の山と城〜手前の草原）。
  static const _visibleBand = 0.58;

  static double _imageHeightFor(double w, double h) {
    final byWidth = w / PlazaLayout.backgroundAspect;
    if (h >= byWidth) return h; // ふつうの縦長の画面: 高さに合わせる
    return byWidth.clamp(h, h / _visibleBand);
  }

  double get worldWidth => imageHeight * PlazaLayout.backgroundAspect;

  /// 横スクロールする中身の幅（絵が画面より狭いときは画面の幅）。
  double get contentWidth => worldWidth > viewWidth ? worldWidth : viewWidth;

  /// 絵の左端（絵が画面より狭いときは真ん中に置く）。
  double get worldLeft => (contentWidth - worldWidth) / 2;

  /// 絵の上端（0以下。幅に合わせて大きくしたときは空の上側がはみ出す）。
  double get imageTop => _height - imageHeight;

  double get initialOffset {
    final max = contentWidth - viewWidth;
    return (worldWidth * PlazaLayout.initialViewLeft).clamp(0.0, max);
  }

  /// スクロール位置 [offset] で画面に見えている範囲（絵の座標・高さ=1）。
  Rect visibleWindow(double offset) {
    const maxU = PlazaLayout.backgroundAspect;
    final left = ((offset - worldLeft) / imageHeight).clamp(0.0, maxU);
    final right =
        ((offset + viewWidth - worldLeft) / imageHeight).clamp(0.0, maxU);
    return Rect.fromLTRB(
      left,
      -imageTop / imageHeight,
      right,
      (_height - imageTop) / imageHeight,
    );
  }
}

class _Fade extends StatelessWidget {
  const _Fade({required this.fromTop});
  final bool fromTop;

  @override
  Widget build(BuildContext context) {
    // 透明なクリーム（Colors.transparent だと白へ抜けて濁る / world_stage.dart と同じ理由）。
    const clear = Color(0x00FBF6EA);
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: fromTop ? Alignment.topCenter : Alignment.bottomCenter,
          end: fromTop ? Alignment.bottomCenter : Alignment.topCenter,
          colors: [
            AppColors.bg,
            fromTop ? AppColors.bg.withValues(alpha: 0.85) : AppColors.bg,
            clear,
          ],
          stops: fromTop ? const [0, 0.4, 1] : const [0, 0.15, 1],
        ),
      ),
    );
  }
}

/// 足元の影（円のぼかしを縦につぶした楕円）。
class _GroundShadow extends StatelessWidget {
  const _GroundShadow();

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) => Transform.scale(
        scaleY: c.maxHeight / c.maxWidth,
        child: OverflowBox(
          maxHeight: c.maxWidth,
          child: SizedBox.square(
            dimension: c.maxWidth,
            child: const DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: [
                    Color(0x8C1C3E12),
                    Color(0x401C3E12),
                    Color(0x001C3E12),
                  ],
                  stops: [0, 0.5, 1],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PlazaChip extends StatelessWidget {
  const _PlazaChip({
    super.key,
    required this.label,
    required this.onTap,
    this.icon,
    this.highlight = false,
  });

  final String label;
  final IconData? icon;
  final bool highlight;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: highlight
          ? AppColors.primarySoft
          : AppColors.bg.withValues(alpha: 0.9),
      borderRadius: AppRadius.pillR,
      elevation: 1,
      shadowColor: AppColors.textPrimary.withValues(alpha: 0.3),
      child: InkWell(
        onTap: onTap,
        borderRadius: AppRadius.pillR,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpace.md,
            AppSpace.xs + 2,
            AppSpace.sm,
            AppSpace.xs + 2,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(icon, size: 18, color: AppColors.primaryDeep),
                const SizedBox(width: AppSpace.xs),
              ],
              Text(label, style: AppType.bodyStrong.copyWith(fontSize: 13)),
              const Icon(
                Icons.chevron_right_rounded,
                size: 18,
                color: AppColors.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ShareButton extends StatelessWidget {
  const _ShareButton({required this.busy, required this.onTap});
  final bool busy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: 'この景色をシェア',
      child: Material(
        color: AppColors.primary,
        shape: const CircleBorder(),
        elevation: 2,
        shadowColor: AppColors.primaryDeep,
        child: InkWell(
          key: const Key('plaza-share'),
          customBorder: const CircleBorder(),
          onTap: busy ? null : onTap,
          child: SizedBox.square(
            dimension: 36,
            child: Center(
              child: busy
                  ? const SizedBox.square(
                      dimension: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: AppColors.onPrimary,
                      ),
                    )
                  : const Icon(
                      Icons.ios_share_rounded,
                      size: 18,
                      color: AppColors.onPrimary,
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 0匹のときの説明（オーナー要望: 孵化したらキャラが追加されていくことを伝える）。
class _EmptyPlazaCard extends StatelessWidget {
  const _EmptyPlazaCard({required this.onOpenEggs});
  final VoidCallback onOpenEggs;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: AppSpace.xl),
      padding: const EdgeInsets.fromLTRB(
        AppSpace.lg,
        AppSpace.lg,
        AppSpace.lg,
        AppSpace.md,
      ),
      decoration: BoxDecoration(
        color: AppColors.bg.withValues(alpha: 0.93),
        borderRadius: AppRadius.lgR,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('ここはMofiたちの広場', style: AppType.title),
          const SizedBox(height: AppSpace.sm),
          Text(
            '卵が孵化すると、仲間になったMofiが\nここに集まってきます。',
            style: AppType.caption,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: AppSpace.md),
          PrimaryButton(label: 'たまごを見る', onPressed: onOpenEggs),
        ],
      ),
    );
  }
}

/// 横スクロールの位置（広場が左右に続いていることの手がかり）。
class _ScrollTrack extends StatelessWidget {
  const _ScrollTrack({required this.controller});
  final ScrollController controller;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        if (!controller.hasClients ||
            !controller.position.hasContentDimensions ||
            controller.position.maxScrollExtent <= 0) {
          return const SizedBox.shrink();
        }
        final pos = controller.position;
        final total = pos.maxScrollExtent + pos.viewportDimension;
        const trackWidth = 56.0;
        final thumb = trackWidth * pos.viewportDimension / total;
        final left = (trackWidth - thumb) *
            (pos.pixels / pos.maxScrollExtent).clamp(0.0, 1.0);
        return Container(
          width: trackWidth,
          height: 5,
          decoration: BoxDecoration(
            color: AppColors.bg.withValues(alpha: 0.55),
            borderRadius: AppRadius.pillR,
          ),
          child: Stack(
            children: [
              Positioned(
                left: left,
                width: thumb,
                top: 0,
                bottom: 0,
                child: const DecoratedBox(
                  decoration: BoxDecoration(
                    color: AppColors.bg,
                    borderRadius: AppRadius.pillR,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _ScrollHint extends StatelessWidget {
  const _ScrollHint();

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(
            Icons.keyboard_double_arrow_down_rounded,
            size: 16,
            color: AppColors.textSecondary,
          ),
          const SizedBox(width: AppSpace.xs),
          Text('下にスクロールで 卵・きのうの結果', style: AppType.caption),
        ],
      ),
    );
  }
}

/// シェアの種類を選ぶシート。
class _ShareModeSheet extends StatelessWidget {
  const _ShareModeSheet();

  @override
  Widget build(BuildContext context) {
    Widget option(
      PlazaShareMode mode,
      IconData icon,
      String title,
      String sub,
    ) =>
        ListTile(
          key: ValueKey('plaza-share-${mode.name}'),
          leading: Icon(icon, color: AppColors.primary),
          title: Text(title, style: AppType.bodyStrong),
          subtitle: Text(sub, style: AppType.caption),
          onTap: () => Navigator.of(context).pop(mode),
        );
    // 地色は Material で敷く（DecoratedBox だと ListTile の押した波紋が隠れる）。
    return Material(
      color: AppColors.bg,
      borderRadius: const BorderRadius.vertical(
        top: Radius.circular(AppRadius.lg),
      ),
      clipBehavior: Clip.antiAlias,
      child: SafeArea(
        top: false,
        minimum: const EdgeInsets.symmetric(vertical: AppSpace.md),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpace.sm),
              child: Text('この景色をシェア', style: AppType.title),
            ),
            option(
              PlazaShareMode.whole,
              Icons.panorama_rounded,
              '広場ぜんたい',
              '左右に続く広場を1枚に。広場にいる子がみんな入ります',
            ),
            option(
              PlazaShareMode.visible,
              Icons.crop_portrait_rounded,
              'いま見えている範囲',
              'スクロールして選んだ景色をそのまま',
            ),
          ],
        ),
      ),
    );
  }
}
