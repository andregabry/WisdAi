# Pipeline de áudio

`WisdLiveAudioEngine` usa AVAudioEngine, converte a entrada para mono 16 kHz e usa um buffer para a reprodução a 24 kHz. O VAD sinaliza fala, pausas, fim de turno e interrupção. Em interrupção, o coordenador limpa a reprodução, cancela a geração e passa a ignorar eventos do turno anterior. O worker serializa inferência e carregamento explícito.

Verificações pendentes em dispositivo incluem eco com alto-falante, microfones alternativos, mudança de saída, falha e recuperação, backpressure, pausas naturais e latência de interrupção medida no som reproduzido.
