<template>
  <div class="playtest">
    <strong>Arcade Playtest</strong>
    <button @click="refresh">Refresh</button>
    <div>{{ status.suite }} {{ status.index }}/{{ status.total }} {{ status.step }}</div>
    <div>{{ status.last }}</div>
    <template v-if="status.question">
      <p>{{ status.question }}</p>
      <label>Note <input v-model="note" /></label>
      <button @click="answer('pass')">Pass</button>
      <button @click="answer('fail')">Fail</button>
      <button @click="answer('skip')">Skip</button>
    </template>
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
  const encoded = JSON.stringify(note.value)
  api.engineLua(`if arcadePlaytest then arcadePlaytest.answer("${value}", ${encoded}) end`)
  note.value = ''
}
onMounted(refresh)
</script>
<style scoped>
.playtest { padding: 0.5rem; background: rgba(0, 0, 0, 0.8); color: white; }
button, input { margin: 0.25rem; }
</style>
