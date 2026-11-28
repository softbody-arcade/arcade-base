<template>
  <div class="playtest">
    <strong>Arcade Playtest</strong>
    <button @click="refresh">Refresh</button>
    <div>{{ status.suite }} {{ status.index }}/{{ status.total }} {{ status.step }}</div>
    <div>P {{ status.counts?.pass || 0 }} · F {{ status.counts?.fail || 0 }} · S {{ status.counts?.skip || 0 }}</div>
    <div class="last">{{ status.last }}</div>
    <div v-if="status.question" class="question">
      <h3>Question</h3>
      <p>{{ status.question }}</p>
      <label>Note <input v-model="note" /></label>
      <button @click="answer('pass')">Pass</button>
      <button @click="answer('fail')">Fail</button>
      <button @click="answer('skip')">Skip</button>
    </div>
  </div>
</template>
<script setup>
import { ref, onMounted } from 'vue'
import { useEvents } from '@/services/events'
import { useBridge } from '@/bridge'
const { api } = useBridge()
const status = ref({})
const note = ref('')
useEvents().on('ArcadePlaytestStatus', data => { status.value = data || {} })
function refresh() { api.engineLua('if arcadePlaytest then arcadePlaytest.status() end') }
function answer(value) {
  const clean = note.value.replace(/[\x00-\x1f\x7f-\x9f]/g, '')
  const encoded = '"' + Array.from(new TextEncoder().encode(clean), byte => {
    if (byte === 34 || byte === 92) return '\\' + String.fromCharCode(byte)
    if (byte < 32 || byte > 126) return '\\' + String(byte).padStart(3, '0')
    return String.fromCharCode(byte)
  }).join('') + '"'
  api.engineLua(`if arcadePlaytest then arcadePlaytest.answer("${value}", ${encoded}) end`)
  note.value = ''
}
onMounted(refresh)
</script>
<style scoped>
.playtest { height: 100%; box-sizing: border-box; overflow: auto; padding: 0.5rem; background: rgba(0, 0, 0, 0.8); color: white; }
button, input { background: #fff; color: #111; border: 1px solid #777; }
button { min-height: 2.5em; margin-right: 0.75em; }
.last { overflow-wrap: anywhere; max-height: 4em; overflow: auto; }
.question { border: 2px solid #f5ca55; padding: 0.4rem; }
h3 { margin: 0; }
</style>
