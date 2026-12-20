import 'package:flutter_test/flutter_test.dart';
import 'package:quickshare_app/core/models.dart';

void main() {
  test('Member/Signal/ChatMessage JSON 解析宽松且字段正确', () {
    final member = Member.fromJson(<String, dynamic>{
      'userId': 'u_1',
      'username': '用户1234',
      'role': 'host',
      'micOn': true,
      'muted': false,
      'isController': true,
      'quality': 'hd',
      'device': 'android',
    });
    expect(member.isHost, isTrue);
    expect(member.quality, QsLayer.hd);
    expect(member.device, DeviceKind.android);

    final signal = Signal.fromJson(<String, dynamic>{
      'peer': 'pub',
      'kind': 'ice',
      'candidate': 'candidate:1',
      'sdpMid': '0',
      'sdpMLineIndex': 0,
    });
    expect(signal.toJson()['kind'], 'ice');

    final chat = ChatMessage.fromJson(<String, dynamic>{
      'id': 'm1',
      'userId': 'u_2',
      'username': 'x',
      'text': 'hello',
      'kind': 'danmaku',
      'ts': 1,
    });
    expect(chat.isDanmaku, isTrue);
  });

  test('未知/缺失字段不崩溃（向前兼容）', () {
    final member = Member.fromJson(<String, dynamic>{});
    expect(member.username, '');
    expect(member.quality, QsLayer.auto);
    final room = RoomInfo.fromJson(<String, dynamic>{});
    expect(room.role, MemberRole.viewer);
    final snapshot = RoomSnapshot.fromJson(<String, dynamic>{'members': <dynamic>[]});
    expect(snapshot.members, isEmpty);
  });

  test('ControlEvent 序列化带 seq，且不写入空字段', () {
    const event = ControlEvent(kind: 'mouse.move', x: 0.25, y: 0.5);
    final json = event.toJson(7);
    expect(json['seq'], 7);
    expect(json['x'], 0.25);
    expect(json.containsKey('button'), isFalse);
  });
}
