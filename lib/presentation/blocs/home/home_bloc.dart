import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:logger/logger.dart';
import '../../../core/services/download_service.dart';

part 'home_event.dart';
part 'home_state.dart';

class HomeBloc extends Bloc<HomeEvent, HomeState> {
  HomeBloc({
    DownloadService? service,
  })  : _downloadService = service,
        super(HomeInitial()) {
    on<HomeStartedEvent>(_onHomeStarted);
  }

  final DownloadService? _downloadService;

  Future<void> _onHomeStarted(
    HomeStartedEvent event,
    Emitter<HomeState> emit,
  ) async {
    emit(HomeLoading());

    // 🔒 PRIVACY: Ensure existing downloads have .nomedia protection in background
    _ensureDownloadPrivacy();

    await Future.delayed(const Duration(seconds: 2));
    emit(HomeLoaded(data: 'Initial Data'));
  }

  // Ensure download privacy protection in background
  void _ensureDownloadPrivacy() {
    try {
      final downloadService = _downloadService;
      if (downloadService == null) return;
      downloadService.ensurePrivacyProtection().catchError((e) {
        Logger().w('HomeBloc: Failed to ensure download privacy: $e');
      });
    } catch (e) {
      Logger().w('HomeBloc: Error accessing download service for privacy: $e');
    }
  }
}
