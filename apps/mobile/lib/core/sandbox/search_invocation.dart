import 'dart:async';

import 'package:dio/dio.dart';

final _searchInvocationKey = Object();

/// Carries one local search's cancellation through the runner's dispatch and
/// source helpers, without storing it on a shared source or Dio client.
CancelToken? get searchInvocationToken =>
    Zone.current[_searchInvocationKey] as CancelToken?;

Future<T> runSearchInvocation<T>(CancelToken token, Future<T> Function() run) =>
    runZoned(run, zoneValues: {_searchInvocationKey: token});
